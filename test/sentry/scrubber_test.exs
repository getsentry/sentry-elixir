defmodule Sentry.ScrubberTest.LeakyStruct do
  @moduledoc false
  defstruct [:card_number, :name]
end

defmodule Sentry.ScrubberTest do
  use ExUnit.Case, async: true

  alias Sentry.Scrubber
  alias Sentry.ScrubberTest.LeakyStruct

  describe "new/1" do
    test "new/0 builds an all-defaults scrubber" do
      scrubber = Scrubber.new()

      assert %Scrubber{} = scrubber

      for field <- Scrubber.scrubber_names() do
        assert is_function(Map.fetch!(scrubber, field), 1)
      end
    end

    test "uses the given per-field scrubber and defaults the rest" do
      conn = %Plug.Conn{
        params: %{"password" => "hunter2"},
        req_headers: [{"authorization", "Bearer x"}, {"x-keep", "yes"}]
      }

      scrubber = Scrubber.new(body_scrubber: fn _conn -> %{"marker" => "custom"} end)

      assert scrubber.body_scrubber.(conn) == %{"marker" => "custom"}

      assert scrubber.header_scrubber.(conn) == [
               {"authorization", "[Filtered]"},
               {"x-keep", "yes"}
             ]
    end

    test "does not register the scrubber for the process" do
      _ = Scrubber.new(body_scrubber: fn _conn -> %{"marker" => "unregistered"} end)

      conn = %Plug.Conn{params: %{"password" => "hunter2"}}
      assert Scrubber.scrub(conn).params == %{"password" => "[Filtered]"}
    end
  end

  describe "scrub/2" do
    test "redacts sensitive top-level keys" do
      assert Scrubber.scrub(%{"password" => "x", "ok" => 1}) ==
               %{"password" => "[Filtered]", "ok" => 1}
    end

    test "leaves a key that is not valid UTF-8 alone rather than failing on it" do
      assert Scrubber.scrub(%{<<0xC3, 0x28>> => "value", "password" => "x"}) ==
               %{<<0xC3, 0x28>> => "value", "password" => Scrubber.scrubbed_value()}
    end

    test "redacts a key that contains a sensitive term in any casing" do
      assert Scrubber.scrub(%{"X-Auth-Token" => "x"}) == %{"X-Auth-Token" => "[Filtered]"}
    end

    test "leaves a key containing no sensitive term untouched" do
      assert Scrubber.scrub(%{"page" => "2"}) == %{"page" => "2"}
    end

    test "redacts sensitive keys given as atoms (e.g. struct fields)" do
      assert Scrubber.scrub(%{password: "x", ok: 1}) ==
               %{password: "[Filtered]", ok: 1}
    end

    test "recurses into nested maps" do
      assert Scrubber.scrub(%{"outer" => %{"secret" => "shh"}}) ==
               %{"outer" => %{"secret" => "[Filtered]"}}
    end

    test "recurses into lists of maps" do
      assert Scrubber.scrub(%{"items" => [%{"passwd" => "1"}, %{"ok" => 2}]}) ==
               %{"items" => [%{"passwd" => "[Filtered]"}, %{"ok" => 2}]}
    end

    test "redacts credit-card-shaped values" do
      assert Scrubber.scrub(%{"cc" => "4111111111111111"}) ==
               %{"cc" => "[Filtered]"}
    end

    test "scrubs structs by converting them to maps" do
      uri = URI.parse("http://example.com")
      assert %{"u" => scrubbed} = Scrubber.scrub(%{"u" => uri})
      assert is_map(scrubbed)
      refute Map.has_key?(scrubbed, :__struct__)
    end

    test "respects custom :keys option" do
      assert Scrubber.scrub(%{"api_key" => "x", "password" => "y"}, keys: ["api_key"]) ==
               %{"api_key" => "[Filtered]", "password" => "y"}
    end

    test "leaves non-sensitive values untouched" do
      data = %{"name" => "alice", "age" => 30}
      assert Scrubber.scrub(data) == data
    end
  end

  describe "drop_keys/2" do
    test "drops sensitive header keys case-insensitively and by substring by default" do
      assert Scrubber.drop_keys(%{
               "authorization" => "Bearer x",
               "X-Api-Key" => "secret",
               "Proxy-Authorization" => "Basic y",
               "Set-Cookie" => "s=1",
               "x-trace" => "1"
             }) == %{"x-trace" => "1"}
    end

    test "respects custom :keys option with exact match" do
      assert Scrubber.drop_keys(
               %{"X-Secret" => "1", "x-trace" => "1", "x-trace-id" => "2"},
               keys: ["x-trace"]
             ) == %{"X-Secret" => "1", "x-trace-id" => "2"}
    end

    test "default_header_keys retains explicit authorization and authentication entries" do
      assert "authorization" in Scrubber.default_header_keys()
      assert "authentication" in Scrubber.default_header_keys()
      assert "cookie" in Scrubber.default_header_keys()
    end
  end

  describe "scrub_url/2" do
    test "redacts sensitive query parameters" do
      url = "http://example.com/foo?password=secret&visible=ok"
      scrubbed = Scrubber.scrub_url(url)
      refute scrubbed =~ "secret"
      assert scrubbed =~ "visible=ok"
    end

    test "passes through URLs without query strings" do
      assert Scrubber.scrub_url("http://example.com/foo") == "http://example.com/foo"
    end

    test "leaves everything it does not redact exactly as it arrived" do
      url = "http://example.com/reset%20me?password=x&keep=hello%20there&flag"

      assert Scrubber.scrub_url(url) ==
               "http://example.com/reset%20me?password=#{Scrubber.scrubbed_value()}&keep=hello%20there&flag"
    end

    test "preserves scheme, host, port, and path" do
      scrubbed = Scrubber.scrub_url("https://example.com:8443/p?secret=x")
      assert scrubbed =~ "https://example.com:8443/p?"
      refute scrubbed =~ "secret=x"
    end
  end

  describe "scrub/2 with a Plug.Conn field" do
    test ":headers redacts sensitive query params carried by the referer" do
      conn = %Plug.Conn{
        req_headers: [
          {"referer", "http://example.com/reset?token=hunter2&page=2"},
          {"user-agent", "a browser"}
        ]
      }

      assert [{"referer", referer}, {"user-agent", "a browser"}] =
               Scrubber.scrub(conn, :headers)

      refute referer =~ "hunter2"
      assert referer == "http://example.com/reset?token=#{Scrubber.scrubbed_value()}&page=2"
    end

    test ":headers leaves a referer without a query string alone" do
      conn = %Plug.Conn{req_headers: [{"referer", "http://example.com/reset"}]}

      assert [{"referer", "http://example.com/reset"}] = Scrubber.scrub(conn, :headers)
    end

    test ":headers replaces sensitive header values with [Filtered]" do
      conn = %Plug.Conn{
        req_headers: [
          {"authorization", "Bearer hunter2"},
          {"proxy-authorization", "Basic secret"},
          {"X-Api-Key", "key-123"},
          {"x-csrf-token", "csrf-123"},
          {"x-auth-token", "tok-123"},
          {"x-session-id", "sid-123"},
          {"cookie", "s=1"},
          {"referer", "http://example.com/ok"},
          {"x-request-id", "req-123"}
        ]
      }

      assert Scrubber.scrub(conn, :headers) == [
               {"authorization", "[Filtered]"},
               {"proxy-authorization", "[Filtered]"},
               {"X-Api-Key", "[Filtered]"},
               {"x-csrf-token", "[Filtered]"},
               {"x-auth-token", "[Filtered]"},
               {"x-session-id", "[Filtered]"},
               {"cookie", "[Filtered]"},
               {"referer", "http://example.com/ok"},
               {"x-request-id", "req-123"}
             ]
    end

    test ":url scrubs sensitive query parameters" do
      conn = %Plug.Conn{
        scheme: :http,
        host: "example.com",
        port: 80,
        request_path: "/foo",
        query_string: "password=secret&visible=ok"
      }

      scrubbed = Scrubber.scrub(conn, :url)

      refute scrubbed =~ "secret"
      assert scrubbed =~ "visible=ok"
      assert scrubbed =~ "http://example.com/foo?"
      # equivalent to scrubbing the URL directly
      assert scrubbed == Scrubber.scrub_url(Plug.Conn.request_url(conn))
    end

    test "a nil :url_scrubber leaves the URL unchanged" do
      conn = %Plug.Conn{
        scheme: :http,
        host: "example.com",
        port: 80,
        request_path: "/foo",
        query_string: "password=secret&visible=ok"
      }

      :ok = Scrubber.put_conn_scrubber(url_scrubber: nil)

      assert Scrubber.get(:url_scrubber).(conn) == Plug.Conn.request_url(conn)
      assert Scrubber.get(:url_scrubber).(conn) =~ "password=secret"
    end
  end

  describe "scrub_query_string/2" do
    test "redacts sensitive params" do
      scrubbed = Scrubber.scrub_query_string("password=hunter2&visible=ok")
      refute scrubbed =~ "hunter2"
      assert scrubbed =~ "visible=ok"
    end

    test "matches keys that are not valid UTF-8" do
      # A query string is arbitrary bytes, so a percent-encoded key can decode to
      # something that is not valid UTF-8 at all. Case-insensitive matching must
      # cope with that: scrubbing runs while an error is already being reported.
      scrubbed = Scrubber.scrub_query_string("%FF%FEtoken=hunter2&keep=ok")

      refute scrubbed =~ "hunter2"
      assert scrubbed =~ "keep=ok"
    end

    test "leaves the placeholder readable rather than percent-encoding it" do
      scrubbed = Scrubber.scrub_query_string("password=hunter2")

      assert scrubbed == "password=[Filtered]"
      refute scrubbed =~ "%5B"
    end

    test "passes through params it keeps byte for byte" do
      assert Scrubber.scrub_query_string("greeting=hello%20there") == "greeting=hello%20there"
      assert Scrubber.scrub_query_string("greeting=hello+there") == "greeting=hello+there"
      assert Scrubber.scrub_query_string("a=1&&b=2") == "a=1&&b=2"
      assert Scrubber.scrub_query_string("flag&visible=ok") == "flag&visible=ok"
    end

    test "keeps the key as it was sent when redacting its value" do
      assert Scrubber.scrub_query_string("Reset%2DToken=abc") ==
               "Reset%2DToken=#{Scrubber.scrubbed_value()}"
    end

    test "does not raise on malformed percent-encoding" do
      assert Scrubber.scrub_query_string("a=%ZZ") == "a=%ZZ"
    end

    test "still redacts credit-card-shaped values" do
      assert Scrubber.scrub_query_string("card=4111+1111+1111+1111&keep=a+b") ==
               "card=#{Scrubber.scrubbed_value()}&keep=a+b"
    end
  end

  describe "scrub/1 with no registered scrubber" do
    setup do
      conn = %Plug.Conn{
        # `Plug.Conn.fetch_cookies/2` parses incoming Cookie headers into both
        # `cookies` and `req_cookies`. Apps using Plug.Session also see the
        # encoded session cookie here.
        cookies: %{
          "_my_app_session" => "SFMyNTY.g3QAAAACbQAAAAtfY3Nyb..."
        },
        req_cookies: %{
          "_my_app_session" => "SFMyNTY.g3QAAAACbQAAAAtfY3Nyb...",
          "user_remember_me" => "abc123-remember-token"
        },
        req_headers: [
          {"authorization", "Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signature"},
          {"cookie", "_my_app_session=...; user_remember_me=abc123"},
          {"x-request-id", "req-abc-123"}
        ],
        params: %{
          "user" => %{"email" => "alice@example.com", "password" => "hunter2"},
          "_csrf_token" => "csrf-leaky-token"
        },
        body_params: %{
          "user" => %{"email" => "alice@example.com", "password" => "hunter2"}
        },
        query_params: %{
          "redirect_to" => "/dashboard",
          "secret" => "password-reset-token-xyz"
        },
        # Guardian.Plug.LoadResource and custom auth plugs put the loaded user
        # struct here. Pow uses conn.assigns[:current_user] by default.
        assigns: %{
          current_user: %{
            id: 1,
            email: "alice@example.com",
            password_hash: "$2b$12$leaky.bcrypt.hash.value.here"
          },
          jwt_claims: %{"sub" => "1", "exp" => 1_700_000_000, "secret" => "claim-secret"}
        },
        # Guardian stores the raw JWT and decoded claims here. Plug.Session
        # puts the session data here. Phoenix populates its own routing /
        # dispatch metadata here.
        private: %{
          guardian_default_token: "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signature",
          guardian_default_claims: %{"sub" => "1", "exp" => 1_700_000_000},
          plug_session: %{"user_id" => 1, "_csrf_token" => "csrf-token-xyz"},
          phoenix_endpoint: SomeApp.Endpoint,
          phoenix_controller: SomeApp.PageController
        },
        scheme: :https,
        host: "example.com",
        port: 443,
        request_path: "/users",
        path_info: ["users"],
        path_params: %{"id" => "42", "secret" => "leak"},
        query_string: "page=2&secret=leak",
        method: "POST"
      }

      %{conn: conn, scrubbed: Scrubber.scrub(conn)}
    end

    test "clears cookies and req_cookies", %{scrubbed: scrubbed} do
      assert scrubbed.cookies == %{}
      assert scrubbed.req_cookies == %{}
    end

    test "filters sensitive req_headers case-insensitively and keeps list shape",
         %{scrubbed: scrubbed} do
      assert scrubbed.req_headers == [
               {"authorization", "[Filtered]"},
               {"cookie", "[Filtered]"},
               {"x-request-id", "req-abc-123"}
             ]

      assert is_list(scrubbed.req_headers)
    end

    test "scrubs params with default sensitive keys", %{scrubbed: scrubbed} do
      assert scrubbed.params == %{
               "user" => %{"email" => "alice@example.com", "password" => "[Filtered]"},
               "_csrf_token" => "[Filtered]"
             }
    end

    test "mirrors the scrubbed params onto body_params (shares :body_scrubber)",
         %{scrubbed: scrubbed} do
      # body_params is wired to the same configurable :body_scrubber as params,
      # so it reflects the body scrubber's output rather than its own raw value.
      assert scrubbed.body_params == scrubbed.params
    end

    test "scrubs query_params with default sensitive keys", %{scrubbed: scrubbed} do
      assert scrubbed.query_params == %{
               "redirect_to" => "/dashboard",
               "secret" => "[Filtered]"
             }
    end

    test "clears assigns wholesale", %{scrubbed: scrubbed} do
      # Auth libraries put current_user + password_hash + JWT claims here.
      # No reliable key-based heuristic — clear the whole map.
      assert scrubbed.assigns == %{}
    end

    test "reduces private to the allow-listed framework metadata", %{scrubbed: scrubbed} do
      # Phoenix routing metadata is retained (high-signal for triage); Guardian
      # tokens and the decoded Plug.Session payload are dropped.
      assert scrubbed.private == %{
               phoenix_endpoint: SomeApp.Endpoint,
               phoenix_controller: SomeApp.PageController
             }

      refute Map.has_key?(scrubbed.private, :plug_session)
      refute Map.has_key?(scrubbed.private, :guardian_default_token)
      refute Map.has_key?(scrubbed.private, :guardian_default_claims)
    end

    test "leaves a request_path the url scrubber does not touch unchanged", %{scrubbed: scrubbed} do
      assert scrubbed.request_path == "/users"
      assert scrubbed.path_info == ["users"]
    end

    test "scrubs path_params with default sensitive keys", %{scrubbed: scrubbed} do
      assert scrubbed.path_params == %{"id" => "42", "secret" => "[Filtered]"}
    end

    test "scrubs sensitive params out of query_string", %{scrubbed: scrubbed} do
      refute scrubbed.query_string =~ "leak"
      assert scrubbed.query_string =~ "page=2"
    end

    test "preserves the request method", %{scrubbed: scrubbed} do
      assert scrubbed.method == "POST"
    end

    test "returns a %Plug.Conn{} struct", %{scrubbed: scrubbed} do
      assert is_struct(scrubbed, Plug.Conn)
    end

    test "passes %Plug.Conn.Unfetched{} through (body_params mirrors params, query_params untouched)" do
      conn = %Plug.Conn{
        params: %Plug.Conn.Unfetched{aspect: :params},
        body_params: %Plug.Conn.Unfetched{aspect: :body_params},
        query_params: %Plug.Conn.Unfetched{aspect: :query_params}
      }

      scrubbed = Scrubber.scrub(conn)

      # params/body_params share the Unfetched-safe :body_scrubber default, so
      # body_params reflects the (unfetched) params rather than its own value.
      assert scrubbed.params == %Plug.Conn.Unfetched{aspect: :params}
      assert scrubbed.body_params == %Plug.Conn.Unfetched{aspect: :params}
      # query_params keeps the fixed :params strategy, which leaves Unfetched alone.
      assert scrubbed.query_params == %Plug.Conn.Unfetched{aspect: :query_params}
    end

    test "scrubs sensitive params from query_string" do
      conn = %Plug.Conn{
        query_string: "password=secret&token=abc&card=4242424242424242&keep=ok"
      }

      scrubbed = Scrubber.scrub(conn).query_string

      refute scrubbed =~ "secret"
      refute scrubbed =~ "4242424242424242"
      refute scrubbed =~ "abc"
      assert scrubbed =~ "keep=ok"
    end

    test "keeps the conn's own path when the url scrubber returns a non-binary" do
      :ok = Scrubber.put_conn_scrubber(url_scrubber: fn _conn -> :not_a_url end)

      conn = %Plug.Conn{request_path: "/users", path_info: ["users"]}

      scrubbed = Scrubber.scrub(conn)

      assert scrubbed.request_path == "/users"
      assert scrubbed.path_info == ["users"]
    end

    test "still scrubs sensitive query params when the url scrubber is disabled" do
      :ok = Scrubber.put_conn_scrubber(url_scrubber: nil)

      conn = %Plug.Conn{query_string: "password=secret&keep=ok"}

      scrubbed = Scrubber.scrub(conn).query_string

      refute scrubbed =~ "secret"
      assert scrubbed =~ "keep=ok"
    end
  end

  describe "scrub/2 with conn field overrides" do
    test ":clear override replaces additional fields with %{}" do
      conn = %Plug.Conn{
        params: %{"password" => "hunter2"},
        assigns: %{current_user: %{password_hash: "secret"}},
        private: %{guardian_token: "jwt"}
      }

      scrubbed = Scrubber.scrub(conn, assigns: :clear, private: :clear)

      # default fields still scrubbed
      assert scrubbed.params == %{"password" => "[Filtered]"}
      # overridden fields cleared wholesale
      assert scrubbed.assigns == %{}
      assert scrubbed.private == %{}
    end

    test ":params override scrubs the named field by default sensitive keys" do
      conn = %Plug.Conn{
        body_params: %{"user" => %{"password" => "hunter2", "email" => "a@b.c"}},
        query_params: %{"secret" => "leak", "page" => "1"}
      }

      scrubbed = Scrubber.scrub(conn, body_params: :params, query_params: :params)

      assert scrubbed.body_params == %{
               "user" => %{"password" => "[Filtered]", "email" => "a@b.c"}
             }

      assert scrubbed.query_params == %{"secret" => "[Filtered]", "page" => "1"}
    end

    test ":params override leaves %Plug.Conn.Unfetched{} untouched" do
      unfetched = %Plug.Conn.Unfetched{aspect: :body_params}
      conn = %Plug.Conn{body_params: unfetched}

      scrubbed = Scrubber.scrub(conn, body_params: :params)

      assert scrubbed.body_params == unfetched
    end

    test "an override can change a default field's strategy" do
      conn = %Plug.Conn{params: %{"password" => "hunter2", "name" => "Alice"}}

      # default for :params is :body_scrubber (key-based); override to :clear
      scrubbed = Scrubber.scrub(conn, params: :clear)

      assert scrubbed.params == %{}
    end

    test "no overrides behaves like scrub/1" do
      conn = %Plug.Conn{
        cookies: %{"session" => "secret"},
        params: %{"password" => "hunter2"}
      }

      assert Scrubber.scrub(conn, []) == Scrubber.scrub(conn)
    end
  end

  describe ":private_allow_list strategy" do
    setup do
      conn = %Plug.Conn{
        private: %{
          phoenix_controller: SomeApp.PageController,
          phoenix_action: :show,
          phoenix_endpoint: SomeApp.Endpoint,
          phoenix_router: SomeApp.Router,
          plug_session: %{"user_id" => 1, "token" => "secret"},
          guardian_default_token: "eyJhbG.signature"
        }
      }

      %{conn: conn}
    end

    test "keeps default-allow-listed routing keys and drops everything else", %{conn: conn} do
      scrubbed = Scrubber.scrub(conn, private: :private_allow_list)

      assert scrubbed.private == %{
               phoenix_controller: SomeApp.PageController,
               phoenix_action: :show,
               phoenix_endpoint: SomeApp.Endpoint,
               phoenix_router: SomeApp.Router
             }

      refute Map.has_key?(scrubbed.private, :plug_session)
      refute Map.has_key?(scrubbed.private, :guardian_default_token)
    end

    test "honors a custom private_allow_list registered via put_conn_scrubber/1", %{conn: conn} do
      :ok = Scrubber.put_conn_scrubber(private_allow_list: [:phoenix_action])

      scrubbed = Scrubber.scrub(conn, private: :private_allow_list)

      assert scrubbed.private == %{phoenix_action: :show}
    end

    test "an empty allow_list drops all private keys", %{conn: conn} do
      :ok = Scrubber.put_conn_scrubber(private_allow_list: [])

      scrubbed = Scrubber.scrub(conn, private: :private_allow_list)

      assert scrubbed.private == %{}
    end
  end

  describe "default_private_allow_list/0" do
    test "returns Phoenix routing/render metadata keys" do
      allow_list = Scrubber.default_private_allow_list()

      assert :phoenix_controller in allow_list
      assert :phoenix_action in allow_list
      refute :plug_session in allow_list
    end
  end

  describe "put_conn_scrubber/1 + scrub/1" do
    test "registered :body_scrubber wins over the default" do
      conn = %Plug.Conn{params: %{"password" => "hunter2"}}

      :ok = Scrubber.put_conn_scrubber(body_scrubber: fn _ -> %{"marker" => "registered"} end)

      scrubbed = Scrubber.scrub(conn)
      assert scrubbed.params == %{"marker" => "registered"}
    end

    test "a map-returning :header_scrubber still yields list-shaped req_headers" do
      conn = %Plug.Conn{req_headers: [{"authorization", "Bearer x"}, {"x-keep", "yes"}]}

      :ok =
        Scrubber.put_conn_scrubber(
          header_scrubber: fn conn -> conn.req_headers |> Map.new() |> Map.take(["x-keep"]) end
        )

      scrubbed = Scrubber.scrub(conn)
      assert is_list(scrubbed.req_headers)
      assert scrubbed.req_headers == [{"x-keep", "yes"}]
    end

    test "registered {module, function} tuple is invoked with the conn" do
      defmodule TupleScrubber do
        def stamp(_conn), do: %{"marker" => "from-mf"}
      end

      conn = %Plug.Conn{params: %{"password" => "hunter2"}}
      :ok = Scrubber.put_conn_scrubber(body_scrubber: {TupleScrubber, :stamp})

      assert Scrubber.scrub(conn).params == %{"marker" => "from-mf"}
    end

    test "a nil scrubber for a field clears that field to %{}" do
      conn = %Plug.Conn{
        cookies: %{"session" => "secret"},
        req_headers: [{"authorization", "Bearer x"}],
        params: %{"password" => "hunter2"},
        body_params: %{"ssn" => "123-45-6789"}
      }

      :ok = Scrubber.put_conn_scrubber(body_scrubber: nil, cookie_scrubber: nil)

      scrubbed = Scrubber.scrub(conn)
      assert scrubbed.params == %{}
      assert scrubbed.cookies == %{}
      # body_params shares :body_scrubber, so a nil body_scrubber empties it too —
      # the non-default "ssn" key no longer rides along in embedded conns.
      assert scrubbed.body_params == %{}
    end

    test "a custom body_scrubber governs body_params too" do
      conn = %Plug.Conn{
        params: %{"my_secret" => "leak", "name" => "Alice"},
        body_params: %{"my_secret" => "leak", "name" => "Alice"}
      }

      :ok =
        Scrubber.put_conn_scrubber(
          body_scrubber: fn conn -> Map.drop(conn.params, ["my_secret"]) end
        )

      scrubbed = Scrubber.scrub(conn)

      # The custom scrubber drops the non-default "my_secret"; body_params honors
      # it instead of falling back to a fixed default-key scrub that would leak it.
      assert scrubbed.body_params == %{"name" => "Alice"}
      assert scrubbed.body_params == scrubbed.params
    end

    test "missing keys fall back to Sentry.PlugContext defaults" do
      conn = %Plug.Conn{
        cookies: %{"session" => "secret"},
        req_headers: [{"authorization", "Bearer x"}, {"x-keep", "yes"}],
        params: %{"password" => "hunter2", "name" => "Alice"}
      }

      :ok = Scrubber.put_conn_scrubber([])

      scrubbed = Scrubber.scrub(conn)
      assert scrubbed.cookies == %{}
      assert scrubbed.params == %{"password" => "[Filtered]", "name" => "Alice"}
      assert is_list(scrubbed.req_headers)
      assert {"x-keep", "yes"} in scrubbed.req_headers
      assert {"authorization", "[Filtered]"} in scrubbed.req_headers
    end

    test "registration is process-local" do
      conn = %Plug.Conn{params: %{"password" => "hunter2"}}

      task =
        Task.async(fn ->
          :ok = Scrubber.put_conn_scrubber(body_scrubber: fn _ -> %{"marker" => "task-only"} end)
          Scrubber.scrub(conn)
        end)

      task_result = Task.await(task)
      assert task_result.params == %{"marker" => "task-only"}

      # The current process never registered a scrubber, so scrub/1 lazily
      # initializes defaults instead of inheriting the task's marker scrubber.
      scrubbed = Scrubber.scrub(conn)
      assert scrubbed.params == %{"password" => "[Filtered]"}
    end

    test "validates the opts shape on put" do
      assert_raise FunctionClauseError, fn ->
        Scrubber.put_conn_scrubber(Sentry.TestHelpers.invalid_value({"not", "an", "mfa"}))
      end
    end
  end

  describe "scrub/1 dispatch" do
    test "delegates Plug.Conn input to the conn scrubbers" do
      conn = %Plug.Conn{
        cookies: %{"session" => "secret"},
        req_headers: [{"authorization", "Bearer x"}, {"x-keep", "yes"}],
        params: %{"password" => "hunter2"}
      }

      scrubbed = Scrubber.scrub(conn)

      assert is_struct(scrubbed, Plug.Conn)
      assert scrubbed.cookies == %{}
      assert scrubbed.req_headers == [{"authorization", "[Filtered]"}, {"x-keep", "yes"}]
      assert scrubbed.params == %{"password" => "[Filtered]"}
    end

    test "honors a registered conn scrubber for the Plug.Conn dispatch path" do
      defmodule ScrubValueMarkerScrubber do
        def stamp(_conn), do: %{"marker" => "from-registered"}
      end

      :ok = Scrubber.put_conn_scrubber(body_scrubber: {ScrubValueMarkerScrubber, :stamp})

      scrubbed = Scrubber.scrub(%Plug.Conn{params: %{"password" => "hunter2"}})

      assert scrubbed.params == %{"marker" => "from-registered"}
    end

    test "scrubs a plain map with default sensitive keys" do
      assert Scrubber.scrub(%{"password" => "x", "ok" => 1}) ==
               %{"password" => "[Filtered]", "ok" => 1}
    end

    test "returns integers, atoms, binaries, and lists unchanged" do
      assert Scrubber.scrub(42) == 42
      assert Scrubber.scrub(:foo) == :foo
      assert Scrubber.scrub("hello") == "hello"
      assert Scrubber.scrub([1, 2, 3]) == [1, 2, 3]
    end

    test "scrubs non-Plug.Conn structs by converting them to a map" do
      uri = URI.parse("http://example.com/path")

      scrubbed = Scrubber.scrub(uri)

      # The struct is converted to a plain map and scrubbed, never returned as-is.
      refute is_struct(scrubbed)
      assert is_map(scrubbed)
      assert scrubbed.host == "example.com"
    end

    test "redacts value-detectable secrets in a non-Plug.Conn struct" do
      scrubbed = Scrubber.scrub(%LeakyStruct{card_number: "4242424242424242", name: "Alice"})

      refute is_struct(scrubbed)
      # Once the struct is a map, value-based heuristics reach its fields: the
      # credit-card-shaped value is redacted, non-sensitive data is preserved.
      assert scrubbed.card_number == "[Filtered]"
      assert scrubbed.name == "Alice"
    end
  end
end
