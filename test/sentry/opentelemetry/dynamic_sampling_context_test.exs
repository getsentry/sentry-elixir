defmodule Sentry.OpenTelemetry.DynamicSamplingContextTest do
  use Sentry.Case, async: false

  import Sentry.TestHelpers

  alias Sentry.OpenTelemetry.DynamicSamplingContext
  alias Sentry.OpenTelemetry.SpanRecord

  describe "from_baggage/2" do
    test "is the baggage's sentry- entries" do
      assert DynamicSamplingContext.from_baggage("sentry-trace_id=abc,sentry-sampled=true", "abc") ==
               %{"trace_id" => "abc", "sampled" => "true"}
    end

    test "is nil without a trace ID" do
      assert DynamicSamplingContext.from_baggage("sentry-org_id=42", "abc") == nil
      assert DynamicSamplingContext.from_baggage("other-vendor=x", "abc") == nil
      assert DynamicSamplingContext.from_baggage(nil, "abc") == nil
    end

    test "is nil when its trace ID is not the transaction's" do
      assert DynamicSamplingContext.from_baggage("sentry-trace_id=abc,sentry-sampled=true", "def") ==
               nil
    end
  end

  describe "build/2" do
    test "is the sampler's decision from the tracestate and this SDK's identity" do
      put_test_config(
        dsn: "http://public:secret@localhost:1/1",
        environment_name: "test",
        release: "1.2.3",
        org_id: "42"
      )

      span_record = %SpanRecord{
        trace_id: "abc",
        tracestate:
          :otel_tracestate.new([
            {"sentry-sample_rate", "0.25"},
            {"sentry-sample_rand", "0.1"},
            {"sentry-sampled", "true"}
          ])
      }

      assert DynamicSamplingContext.build(span_record, "GET /users") == %{
               "trace_id" => "abc",
               "public_key" => "public",
               "sample_rate" => "0.25",
               "sample_rand" => "0.1",
               "sampled" => "true",
               "release" => "1.2.3",
               "environment" => "test",
               "transaction" => "GET /users",
               "org_id" => "42"
             }
    end

    test "leaves out what is not known" do
      put_test_config(dsn: nil, environment_name: "test", release: nil, org_id: nil)
      span_record = %SpanRecord{trace_id: "abc", tracestate: []}

      assert DynamicSamplingContext.build(span_record, "job.run") == %{
               "trace_id" => "abc",
               "environment" => "test",
               "transaction" => "job.run"
             }
    end

    # :otel_tracestate.get/2 reads a missing member as the empty charlist.
    test "leaves out a sampling member the tracestate lacks" do
      put_test_config(dsn: nil, environment_name: "test", release: nil, org_id: nil)

      span_record = %SpanRecord{
        trace_id: "abc",
        tracestate:
          :otel_tracestate.new([{"sentry-sample_rate", "0.25"}, {"sentry-sampled", "true"}])
      }

      assert DynamicSamplingContext.build(span_record, "job.run") == %{
               "trace_id" => "abc",
               "sample_rate" => "0.25",
               "sampled" => "true",
               "environment" => "test",
               "transaction" => "job.run"
             }
    end

    test "reports a sampling decision inherited without a rate at 1.0" do
      put_test_config(dsn: nil, environment_name: "test", release: nil, org_id: nil)

      span_record = %SpanRecord{
        trace_id: "abc",
        tracestate:
          :otel_tracestate.new([{"sentry-sample_rand", "0.5"}, {"sentry-sampled", "true"}])
      }

      assert %{"sample_rate" => "1.0", "sample_rand" => "0.5", "sampled" => "true"} =
               DynamicSamplingContext.build(span_record, "job.run")
    end
  end
end
