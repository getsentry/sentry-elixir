defmodule Sentry.OpenTelemetry.DynamicSamplingContextTest do
  use Sentry.Case, async: false

  import Sentry.TestHelpers

  alias Sentry.OpenTelemetry.DynamicSamplingContext
  alias Sentry.OpenTelemetry.SpanRecord

  describe "from_baggage/2" do
    test "takes the sentry- members of the baggage, as they are" do
      assert DynamicSamplingContext.from_baggage(
               "sentry-trace_id=abc,sentry-sample_rate=0.25,other-vendor=x,sentry-sampled=true",
               "abc"
             ) == %{"trace_id" => "abc", "sample_rate" => "0.25", "sampled" => "true"}
    end

    test "tolerates whitespace around members, keys and values" do
      assert DynamicSamplingContext.from_baggage(
               " sentry-trace_id = abc ,\tsentry-sample_rate\t=\t0.25\t",
               "abc"
             ) == %{"trace_id" => "abc", "sample_rate" => "0.25"}
    end

    test "drops a member's properties and percent-decodes its value" do
      assert DynamicSamplingContext.from_baggage(
               "sentry-trace_id=abc,sentry-transaction=GET%20%2Fusers;prop=1;other",
               "abc"
             ) == %{"trace_id" => "abc", "transaction" => "GET /users"}
    end

    test "drops members that are no UTF-8 after decoding and members without a value" do
      assert DynamicSamplingContext.from_baggage(
               "sentry-trace_id=abc,sentry-release=%FF,sentry-,sentry-environment,sentry-user=%zz%",
               "abc"
             ) == %{"trace_id" => "abc", "user" => "%zz%"}
    end

    test "is nil past 8,192 bytes, the W3C Baggage size limit" do
      prefix = "sentry-trace_id=abc,sentry-transaction="
      at_limit = prefix <> String.duplicate("x", 8192 - byte_size(prefix))
      assert byte_size(at_limit) == 8192
      assert DynamicSamplingContext.from_baggage(at_limit, "abc")["trace_id"] == "abc"
      assert DynamicSamplingContext.from_baggage(at_limit <> "x", "abc") == nil
    end

    test "is nil past 64 members of any vendor, the W3C Baggage count limit" do
      members = Enum.map(1..63, &"sentry-k#{&1}=v")

      assert DynamicSamplingContext.from_baggage(
               Enum.join(["sentry-trace_id=abc" | members], ","),
               "abc"
             )["trace_id"] == "abc"

      assert DynamicSamplingContext.from_baggage(
               Enum.join(["sentry-trace_id=abc", "a=b" | members], ","),
               "abc"
             ) == nil
    end

    test "is nil without a trace ID" do
      assert DynamicSamplingContext.from_baggage("sentry-org_id=42", "abc") == nil
      assert DynamicSamplingContext.from_baggage("other-vendor=x", "abc") == nil
      assert DynamicSamplingContext.from_baggage("", "abc") == nil
      assert DynamicSamplingContext.from_baggage(nil, "abc") == nil
    end

    test "is nil when its trace ID is not the transaction's" do
      assert DynamicSamplingContext.from_baggage("sentry-trace_id=abc,sentry-sampled=true", "def") ==
               nil
    end
  end

  describe "accept_baggage/1" do
    test "is the baggage up to 8,192 bytes and nil past that" do
      at_limit = String.duplicate("x", 8192)

      assert DynamicSamplingContext.accept_baggage(at_limit) == at_limit
      assert DynamicSamplingContext.accept_baggage(at_limit <> "x") == nil
      assert DynamicSamplingContext.accept_baggage(nil) == nil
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
          {:tracestate,
           [
             {"sentry-sample_rate", "0.25"},
             {"sentry-sample_rand", "0.1"},
             {"sentry-sampled", "true"}
           ]}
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

    # A trace continued without an upstream sample rate is sampled with no
    # sentry-sample_rate member, and :otel_tracestate.get/2 reads a missing
    # member as the empty charlist.
    test "leaves out a sampling member the tracestate lacks" do
      put_test_config(dsn: nil, environment_name: "test", release: nil, org_id: nil)

      span_record = %SpanRecord{
        trace_id: "abc",
        tracestate:
          :otel_tracestate.new([{"sentry-sample_rand", "0.5"}, {"sentry-sampled", "true"}])
      }

      assert DynamicSamplingContext.build(span_record, "job.run") == %{
               "trace_id" => "abc",
               "sample_rand" => "0.5",
               "sampled" => "true",
               "environment" => "test",
               "transaction" => "job.run"
             }
    end
  end
end
