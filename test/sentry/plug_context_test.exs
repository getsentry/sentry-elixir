defmodule Sentry.PlugContextTest do
  use Sentry.Case, async: false
  import ExUnit.CaptureLog
  import Plug.Conn
  import Plug.Test

  setup do
    %{conn: conn(:get, "/test?hello=world")}
  end

  def body_scrubber(conn) do
    Map.take(conn.params, ["foo"])
  end

  def header_scrubber(conn) do
    conn.req_headers |> Map.new() |> Map.take(["x-not-secret-header"])
  end

  def cookie_scrubber(conn) do
    conn.cookies |> Map.new() |> Map.take(["not-secret"])
  end

  def url_scrubber(conn) do
    conn |> Plug.Conn.request_url() |> String.replace(~r/secret-token\/\w+/, "secret-token/****")
  end

  def query_url_scrubber(conn) do
    conn
    |> Plug.Conn.request_url()
    |> String.replace(~r/api_key=[^&]+/, "api_key=[Filtered]")
  end

  def remote_address_reader(conn) do
    case get_req_header(conn, "cf-connecting-ip") do
      [remote_ip | _] -> remote_ip
      _ -> conn.remote_ip
    end
  end

  test "sets request context", %{conn: conn} do
    call(conn, [])

    assert %{
             request: %{
               url: "http://www.example.com/test?hello=world",
               method: "GET",
               query_string: "hello=world",
               data: %{
                 "hello" => "world"
               },
               env: %{
                 "REMOTE_ADDR" => "127.0.0.1",
                 "REMOTE_PORT" => _,
                 "REQUEST_ID" => _,
                 "SERVER_NAME" => "www.example.com",
                 "SERVER_PORT" => 80
               }
             }
           } = Sentry.Context.get_all()
  end

  test "sets request context with real client ip if request is forwarded", %{conn: conn} do
    conn
    |> put_req_header("x-forwarded-for", "10.0.0.1")
    |> call([])

    assert %{
             request: %{
               url: "http://www.example.com/test?hello=world",
               method: "GET",
               query_string: "hello=world",
               data: %{
                 "hello" => "world"
               },
               env: %{
                 "REMOTE_ADDR" => "10.0.0.1",
                 "REMOTE_PORT" => _,
                 "REQUEST_ID" => _,
                 "SERVER_NAME" => "www.example.com",
                 "SERVER_PORT" => 80
               }
             }
           } = Sentry.Context.get_all()
  end

  test "allows configuring request address reader", %{conn: conn} do
    conn
    |> put_req_header("cf-connecting-ip", "10.0.0.2")
    |> call(remote_address_reader: {__MODULE__, :remote_address_reader})

    assert %{"REMOTE_ADDR" => "10.0.0.2"} = Sentry.Context.get_all().request.env
  end

  test "allows configuring body scrubber" do
    conn = conn(:get, "/test?hello=world&foo=bar")
    call(conn, body_scrubber: {__MODULE__, :body_scrubber})

    assert %{
             "foo" => "bar"
           } == Sentry.Context.get_all().request.data
  end

  test "allows configuring header scrubber", %{conn: conn} do
    conn
    |> put_req_header("x-not-secret-header", "not secrets")
    |> put_req_header("x-secret-header", "secrets")
    |> call(header_scrubber: {__MODULE__, :header_scrubber})

    assert %{"x-not-secret-header" => "not secrets"} == Sentry.Context.get_all().request.headers
  end

  test "allows configuring cookie scrubber", %{conn: conn} do
    conn
    |> put_req_header("cookie", "secret=secret;not-secret=not-secret")
    |> call(cookie_scrubber: {__MODULE__, :cookie_scrubber})

    assert %{"not-secret" => "not-secret"} == Sentry.Context.get_all().request.cookies
  end

  test "scrubs the URL by default" do
    conn = conn(:get, "/test?password=hunter2")
    call(conn, [])

    assert "http://www.example.com/test?password=#{Sentry.Scrubber.scrubbed_value()}" ==
             Sentry.Context.get_all().request.url
  end

  test "scrubs query string by default" do
    conn = conn(:get, "/test?password=hunter2&hello=world")
    call(conn, [])

    assert "password=#{Sentry.Scrubber.scrubbed_value()}&hello=world" ==
             Sentry.Context.get_all().request.query_string
  end

  test "allows configuring URL scrubber" do
    conn = conn(:get, "/secret-token/secret")
    call(conn, url_scrubber: {__MODULE__, :url_scrubber})

    assert "http://www.example.com/secret-token/****" == Sentry.Context.get_all().request.url
  end

  test "invokes the configured URL scrubber once while building the request context" do
    test_pid = self()
    conn = conn(:get, "/secret-token/secret")

    call(conn,
      url_scrubber: fn conn ->
        send(test_pid, :url_scrubber_called)
        url_scrubber(conn)
      end
    )

    assert_received :url_scrubber_called
    refute_received :url_scrubber_called
    assert "http://www.example.com/secret-token/****" == Sentry.Context.get_all().request.url
  end

  test "falls back to the default URL scrubber when a custom scrubber raises" do
    conn = conn(:get, "/test?password=hunter2&hello=world")

    log =
      capture_sentry_log(fn ->
        call(conn, url_scrubber: fn _conn -> raise "custom scrubber bug" end)
      end)

    assert "http://www.example.com/test?password=#{Sentry.Scrubber.scrubbed_value()}&hello=world" ==
             Sentry.Context.get_all().request.url

    assert "password=#{Sentry.Scrubber.scrubbed_value()}&hello=world" ==
             Sentry.Context.get_all().request.query_string

    assert log =~ ~r/domain=(\w+\.)*sentry \[error\]\s+:url_scrubber callback failed/
  end

  test "falls back to the default URL scrubber when a custom scrubber throws" do
    conn = conn(:get, "/test?password=hunter2&hello=world")

    log = capture_sentry_log(fn -> call(conn, url_scrubber: fn _conn -> throw(:boom) end) end)

    assert "http://www.example.com/test?password=#{Sentry.Scrubber.scrubbed_value()}&hello=world" ==
             Sentry.Context.get_all().request.url

    assert log =~ ~r/domain=(\w+\.)*sentry \[error\]\s+:url_scrubber callback failed/
  end

  test "falls back to the default body scrubber when a custom scrubber fails" do
    conn = conn(:post, "/error_route", %{"password" => "hunter2", "count" => 334})

    log =
      capture_sentry_log(fn ->
        call(conn, body_scrubber: fn _conn -> raise "custom scrubber bug" end)
      end)

    assert %{"password" => Sentry.Scrubber.scrubbed_value(), "count" => 334} ==
             Sentry.Context.get_all().request.data

    assert log =~ ~r/domain=(\w+\.)*sentry \[error\]\s+:body_scrubber callback failed/
  end

  test "falls back to the default header scrubber when a custom scrubber fails", %{conn: conn} do
    log =
      capture_sentry_log(fn ->
        conn
        |> put_req_header("authorization", "secrets")
        |> put_req_header("content-type", "application/json")
        |> call(header_scrubber: fn _conn -> throw(:boom) end)
      end)

    assert %{"authorization" => "[Filtered]", "content-type" => "application/json"} ==
             Sentry.Context.get_all().request.headers

    assert log =~ ~r/domain=(\w+\.)*sentry \[error\]\s+:header_scrubber callback failed/
  end

  test "falls back to the default cookie scrubber when a custom scrubber fails", %{conn: conn} do
    log =
      capture_sentry_log(fn ->
        conn
        |> put_req_cookie("not-secret", "value")
        |> call(cookie_scrubber: fn _conn -> exit(:boom) end)
      end)

    assert %{} == Sentry.Context.get_all().request.cookies
    assert log =~ ~r/domain=(\w+\.)*sentry \[error\]\s+:cookie_scrubber callback failed/
  end

  test "falls back to the default remote address reader when a custom reader fails", %{conn: conn} do
    log =
      capture_sentry_log(fn ->
        conn
        |> put_req_header("x-forwarded-for", "10.0.0.1")
        |> call(remote_address_reader: fn _conn -> raise "custom reader bug" end)
      end)

    assert %{"REMOTE_ADDR" => "10.0.0.1"} = Sentry.Context.get_all().request.env
    assert log =~ ~r/domain=(\w+\.)*sentry \[error\]\s+:remote_address_reader callback failed/
  end

  test "falls back to the default URL scrubber when a custom scrubber returns a non-binary" do
    conn = conn(:get, "/test?password=hunter2&hello=world")
    call(conn, url_scrubber: fn _conn -> %{unexpected: "value"} end)

    assert "http://www.example.com/test?password=#{Sentry.Scrubber.scrubbed_value()}&hello=world" ==
             Sentry.Context.get_all().request.url

    assert "password=#{Sentry.Scrubber.scrubbed_value()}&hello=world" ==
             Sentry.Context.get_all().request.query_string
  end

  test "uses the configured URL scrubber for query string" do
    conn = conn(:get, "/test?api_key=sk_live_secret123&hello=world")
    call(conn, url_scrubber: {__MODULE__, :query_url_scrubber})

    assert "http://www.example.com/test?api_key=[Filtered]&hello=world" ==
             Sentry.Context.get_all().request.url

    assert "api_key=[Filtered]&hello=world" == Sentry.Context.get_all().request.query_string
  end

  test "url_scrubber: nil falls back to the request URL unchanged" do
    conn = conn(:get, "/test?password=hunter2")
    call(conn, url_scrubber: nil)

    assert "http://www.example.com/test?password=hunter2" ==
             Sentry.Context.get_all().request.url

    assert "password=hunter2" == Sentry.Context.get_all().request.query_string
  end

  test "allows configuring request id header", %{conn: conn} do
    conn
    |> put_resp_header("my-request-id", "abc123")
    |> call(request_id_header: "my-request-id")

    assert %{"REQUEST_ID" => "abc123"} = Sentry.Context.get_all().request.env
  end

  test "default data scrubbing" do
    conn(:post, "/error_route", %{
      "secret" => "world",
      "password" => "test",
      "passwd" => "4242424242424242",
      "credit_card" => "4197 7215 7810 8280",
      "count" => 334,
      "cc" => "4197-7215-7810-8280",
      "another_cc" => "4197721578108280",
      "user" => %{"password" => "mypassword"},
      "payments" => [
        %{"yet_another_cc" => "4197-7215-7810-8280"}
      ]
    })
    |> put_req_cookie("secret", "secretvalue")
    |> put_req_cookie("regular", "value")
    |> put_req_header("authorization", "secrets")
    |> put_req_header("authentication", "secrets")
    |> put_req_header("content-type", "application/json")
    |> call([])

    request_context = Sentry.Context.get_all().request

    assert request_context.headers == %{
             "authorization" => "[Filtered]",
             "authentication" => "[Filtered]",
             "content-type" => "application/json",
             "cookie" => "[Filtered]"
           }

    assert request_context.cookies == %{}

    assert request_context.data == %{
             "another_cc" => "[Filtered]",
             "cc" => "[Filtered]",
             "count" => 334,
             "credit_card" => "[Filtered]",
             "passwd" => "[Filtered]",
             "password" => "[Filtered]",
             "secret" => "[Filtered]",
             "user" => %{"password" => "[Filtered]"},
             "payments" => [
               %{"yet_another_cc" => "[Filtered]"}
             ]
           }
  end

  test "handles data scrubbing with file upload" do
    upload = %Plug.Upload{path: "test/fixtures/my_image.png", filename: "my_image.png"}

    conn = conn(:post, "/error_route", %{"image" => upload, "password" => "my_password"})
    call(conn, [])

    assert Sentry.Context.get_all().request.data == %{
             "password" => "[Filtered]",
             "image" => %{
               content_type: nil,
               filename: "my_image.png",
               path: "test/fixtures/my_image.png"
             }
           }
  end

  describe "scrubber registration" do
    test "registers a conn scrubber accessible via Sentry.Scrubber.scrub/1", %{conn: conn} do
      call(conn, [])

      scrubbed =
        Sentry.Scrubber.scrub(%Plug.Conn{
          cookies: %{"session" => "secret"},
          req_headers: [{"authorization", "Bearer x"}, {"x-keep", "yes"}],
          params: %{"password" => "hunter2", "ok" => "fine"}
        })

      assert scrubbed.cookies == %{}
      assert scrubbed.req_headers == [{"authorization", "[Filtered]"}, {"x-keep", "yes"}]
      assert scrubbed.params == %{"password" => "[Filtered]", "ok" => "fine"}
    end

    test "honors a custom body_scrubber when scrub/1 is called downstream",
         %{conn: conn} do
      call(conn, body_scrubber: {__MODULE__, :body_scrubber})

      scrubbed =
        Sentry.Scrubber.scrub(%Plug.Conn{
          params: %{"foo" => "kept", "bar" => "dropped"}
        })

      assert scrubbed.params == %{"foo" => "kept"}
    end

    test "registers the configured scrubber :conn_private_allow_list", %{conn: conn} do
      Sentry.Test.Config.put(scrubber: [conn_private_allow_list: [:phoenix_action]])

      call(conn, [])

      # call/2 read the config value and registered it, so the :private_allow_list
      # strategy now retains only the configured key.
      scrubbed =
        Sentry.Scrubber.scrub(
          %Plug.Conn{
            private: %{phoenix_action: :show, phoenix_controller: SomeApp.PageController}
          },
          private: :private_allow_list
        )

      assert scrubbed.private == %{phoenix_action: :show}
    end
  end

  defp call(conn, opts) do
    Plug.run(conn, [{Sentry.PlugContext, opts}])
  end

  defp capture_sentry_log(fun), do: capture_log([metadata: [:domain]], fun)
end
