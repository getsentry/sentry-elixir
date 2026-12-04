defmodule Sentry.Opentelemetry.DistributedTracesTest do
  # Asserts only on reported envelopes, never on span-processing internals,
  # so this coverage holds across changes to how spans are processed.

  use Sentry.Case, async: false

  @moduletag send_result: :none

  require OpenTelemetry.Tracer, as: Tracer

  import Sentry.TestHelpers

  @trace_id String.duplicate("a", 32)
  @remote_span_id String.duplicate("b", 16)

  setup do
    setup_bypass()
  end

  describe "a trace continued from an upstream service" do
    test "is reported even when its local root is not a server span", %{bypass: bypass} do
      put_test_config(environment_name: "test", traces_sample_rate: 1.0)
      ref = setup_bypass_envelope_collector(bypass)

      continue_remote_trace()

      Tracer.with_span "job.run" do
        Tracer.with_span "job.step" do
          Process.sleep(1)
        end
      end

      assert [tx] = collect_sentry_transactions(ref, 1, timeout: 1000),
             "nothing was reported for a non-server span under a remote parent"

      assert tx["transaction"] == "job.run"

      trace = tx["contexts"]["trace"]
      assert trace["trace_id"] == @trace_id
      assert trace["parent_span_id"] == @remote_span_id

      assert [step] = tx["spans"]
      assert step["description"] == "job.step"
      assert step["parent_span_id"] == trace["span_id"]
      assert step["trace_id"] == @trace_id

      refute Map.has_key?(trace["data"], "sentry.parent_is_remote")
      refute Enum.any?(tx["spans"], &Map.has_key?(&1["data"], "sentry.parent_is_remote"))
    end

    test "is reported as a single transaction, not one per span", %{bypass: bypass} do
      put_test_config(environment_name: "test", traces_sample_rate: 1.0)
      ref = setup_bypass_envelope_collector(bypass)

      continue_remote_trace()

      Tracer.with_span "job.run" do
        Tracer.with_span "job.step" do
          Tracer.with_span "job.substep" do
            Process.sleep(1)
          end
        end
      end

      transactions = collect_sentry_transactions(ref, 5, timeout: 1000)

      assert length(transactions) == 1,
             "expected one transaction for the whole trace, got: " <>
               inspect(Enum.map(transactions, & &1["transaction"]))

      [tx] = transactions
      assert tx["transaction"] == "job.run"

      span_descriptions = tx["spans"] |> Enum.map(& &1["description"]) |> Enum.sort()
      assert span_descriptions == ["job.step", "job.substep"]
    end
  end

  describe "a trace continued through the W3C traceparent header" do
    test "should deliver the transaction and its nested span when the upstream sampled it",
         %{bypass: bypass} do
      put_test_config(traces_sample_rate: 0.0)
      ref = setup_bypass_envelope_collector(bypass)

      token = continue_remote_trace("01")

      outgoing_headers =
        Tracer.with_span "job.run" do
          Tracer.with_span "job.step" do
            :otel_propagator_text_map.inject(:otel_propagator_trace_context, [])
          end
        end

      :otel_ctx.detach(token)

      assert [tx] = collect_sentry_transactions(ref, 1, timeout: 1000)
      assert tx["transaction"] == "job.run"

      trace = tx["contexts"]["trace"]
      assert trace["trace_id"] == @trace_id
      assert trace["parent_span_id"] == @remote_span_id

      assert [step] = tx["spans"]
      assert step["description"] == "job.step"
      assert step["parent_span_id"] == trace["span_id"]
      assert step["trace_id"] == @trace_id
      assert {"tracestate", tracestate} = List.keyfind(outgoing_headers, "tracestate", 0)
      entries = String.split(tracestate, ",")
      assert "vendor=upstream" in entries
      assert "sentry-sampled=true" in entries

      assert "sentry-sample_rand=" <> sample_rand =
               Enum.find(entries, &String.starts_with?(&1, "sentry-sample_rand="))

      assert {value, ""} = Float.parse(sample_rand)
      assert value >= 0.0 and value < 1.0
      refute Enum.any?(entries, &String.starts_with?(&1, "sentry-sample_rate="))
    end

    test "samples locally when the W3C sampled bit is clear", %{bypass: bypass} do
      put_test_config(traces_sample_rate: 1.0)
      ref = setup_bypass_envelope_collector(bypass)

      token = continue_remote_trace("00")
      run_job()
      :otel_ctx.detach(token)

      assert [tx] = collect_sentry_transactions(ref, 1, timeout: 1000)
      assert tx["contexts"]["trace"]["trace_id"] == @trace_id
      assert [%{"description" => "job.step"}] = tx["spans"]
    end

    test "starts a new trace when the upstream Sentry organization differs", %{bypass: bypass} do
      put_test_config(traces_sample_rate: 1.0, org_id: "1")
      ref = setup_bypass_envelope_collector(bypass)

      token =
        continue_remote_trace("01", "vendor=upstream", [
          {"sentry-trace", "#{@trace_id}-#{@remote_span_id}-1"},
          {"baggage", "sentry-org_id=2"}
        ])

      run_job()
      :otel_ctx.detach(token)

      assert [tx] = collect_sentry_transactions(ref, 1, timeout: 1000)
      refute tx["contexts"]["trace"]["trace_id"] == @trace_id
      refute tx["contexts"]["trace"]["parent_span_id"]
    end

    for {header, headers} <- [{"missing", []}, {"malformed", [{"sentry-trace", "invalid"}]}] do
      test "starts a new trace in strict mode with a #{header} sentry-trace and no incoming org",
           %{bypass: bypass} do
        put_test_config(traces_sample_rate: 1.0, org_id: "1", strict_trace_continuation: true)
        ref = setup_bypass_envelope_collector(bypass)

        token = continue_remote_trace("01", "vendor=upstream", unquote(headers))
        run_job()
        :otel_ctx.detach(token)

        assert [tx] = collect_sentry_transactions(ref, 1, timeout: 1000)
        refute tx["contexts"]["trace"]["trace_id"] == @trace_id
        refute tx["contexts"]["trace"]["parent_span_id"]
      end
    end
  end

  describe "a W3C trace continued with traces_sampler" do
    test "propagates the sampling decision and vendor entries within the tracestate limit" do
      put_test_config(traces_sampler: fn _context -> true end)
      vendor_entries = Enum.map(1..32, &"vendor#{&1}=upstream")
      token = continue_remote_trace("00", Enum.join(vendor_entries, ","))

      outgoing_headers =
        try do
          Tracer.with_span "job.run" do
            :otel_propagator_text_map.inject(:otel_propagator_trace_context, [])
          end
        after
          :otel_ctx.detach(token)
        end

      downstream_context =
        :otel_propagator_text_map.extract_to(
          :otel_ctx.new(),
          :otel_propagator_trace_context,
          outgoing_headers
        )

      downstream_tracestate =
        downstream_context
        |> Tracer.current_span_ctx()
        |> OpenTelemetry.Span.tracestate()
        |> :otel_tracestate.encode_header()
        |> String.split(",")

      {sampling_entries, propagated_vendor_entries} = Enum.split(downstream_tracestate, 3)

      assert "sentry-sampled=true" in sampling_entries
      assert propagated_vendor_entries == Enum.take(vendor_entries, 29)
    end

    for {flags, parent_sampled, sampled} <- [{"01", true, false}, {"00", nil, true}] do
      transactions = if sampled, do: ["job.run"], else: []

      test "samples the local subtree with traces_sampler for W3C flags #{flags}", %{
        bypass: bypass
      } do
        expected_parent_sampled = unquote(parent_sampled)
        sampled = unquote(sampled)
        expected_transactions = unquote(transactions)
        ref = setup_bypass_envelope_collector(bypass)

        put_test_config(
          traces_sampler: fn context ->
            send(
              self(),
              {:sampler_called, context.transaction_context.name, context.parent_sampled}
            )

            sampled
          end
        )

        token = continue_remote_trace(unquote(flags))
        run_job()
        :otel_ctx.detach(token)

        assert_received {:sampler_called, "job.run", ^expected_parent_sampled}
        refute_received {:sampler_called, "job.step", _}

        transactions = collect_sentry_transactions(ref, 1, timeout: 1000)
        assert Enum.map(transactions, & &1["transaction"]) == expected_transactions

        for tx <- transactions do
          assert [%{"description" => "job.step"}] = tx["spans"]
        end
      end
    end
  end

  describe "a trace continued through the sentry-trace header" do
    test "is not reported when the upstream did not sample it", %{bypass: bypass} do
      put_test_config(traces_sample_rate: 1.0)
      ref = setup_bypass_envelope_collector(bypass)

      token = continue_sentry_trace("#{@trace_id}-#{@remote_span_id}-0")
      run_job()
      :otel_ctx.detach(token)

      Tracer.with_span "unrelated.job" do
        Process.sleep(1)
      end

      transactions = collect_sentry_transactions(ref, 2, timeout: 1000)
      assert Enum.map(transactions, & &1["transaction"]) == ["unrelated.job"]
    end

    test "is reported when the upstream sampled it, whatever the local sample rate",
         %{bypass: bypass} do
      put_test_config(traces_sample_rate: 0.0)
      ref = setup_bypass_envelope_collector(bypass)

      token = continue_sentry_trace("#{@trace_id}-#{@remote_span_id}-1")
      run_job()
      :otel_ctx.detach(token)

      assert [tx] = collect_sentry_transactions(ref, 1, timeout: 1000)
      assert tx["contexts"]["trace"]["trace_id"] == @trace_id
    end

    test "is sampled by this service when the upstream deferred the decision",
         %{bypass: bypass} do
      put_test_config(traces_sample_rate: 1.0)
      ref = setup_bypass_envelope_collector(bypass)

      token =
        continue_remote_trace("00", "vendor=upstream", [
          {"sentry-trace", "#{@trace_id}-#{@remote_span_id}"}
        ])

      run_job()
      :otel_ctx.detach(token)

      assert [tx] = collect_sentry_transactions(ref, 1, timeout: 1000)
      assert tx["contexts"]["trace"]["trace_id"] == @trace_id
    end

    test "should suppress the transaction at a zero local rate when the upstream deferred",
         %{bypass: bypass} do
      put_test_config(traces_sample_rate: 0.0)
      ref = setup_bypass_envelope_collector(bypass)

      token = continue_sentry_trace("#{@trace_id}-#{@remote_span_id}")
      run_job()
      :otel_ctx.detach(token)

      assert collect_sentry_transactions(ref, 1, timeout: 1000) == []
    end
  end

  defp continue_remote_trace(flags \\ "01", tracestate \\ "vendor=upstream", headers \\ []) do
    propagator =
      :otel_propagator_text_map_composite.create([
        :trace_context,
        :baggage,
        Sentry.OpenTelemetry.Propagator
      ])

    :otel_propagator_text_map.extract(propagator, [
      {"traceparent", "00-#{@trace_id}-#{@remote_span_id}-#{flags}"},
      {"tracestate", tracestate} | headers
    ])
  end

  defp continue_sentry_trace(sentry_trace) do
    :otel_propagator_text_map.extract(Sentry.OpenTelemetry.Propagator, [
      {"sentry-trace", sentry_trace}
    ])
  end

  defp run_job do
    Tracer.with_span "job.run" do
      Tracer.with_span "job.step" do
        Process.sleep(1)
      end
    end
  end
end
