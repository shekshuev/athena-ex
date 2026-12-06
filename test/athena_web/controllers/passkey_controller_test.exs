defmodule AthenaWeb.PasskeyControllerTest do
  use AthenaWeb.ConnCase, async: false

  import Athena.Factory

  @origin "https://work.athena.test"
  @rp "work.athena.test"
  @password "Password123!"
  @config [origin: @origin, rp_id: @rp, port: 443]

  setup do
    previous = Application.get_env(:athena, :passkey)
    previous_proxies = Application.get_env(:athena, :login_trusted_proxies, [])
    Application.put_env(:athena, :passkey, @config)
    Application.put_env(:athena, :login_trusted_proxies, [])

    on_exit(fn ->
      Application.put_env(:athena, :login_trusted_proxies, previous_proxies)

      if previous,
        do: Application.put_env(:athena, :passkey, previous),
        else: Application.delete_env(:athena, :passkey)
    end)

    :ok
  end

  test "the configured HTTPS origin enables passkeys from any IP", %{conn: conn} do
    assert get(conn, @origin <> ~p"/auth/login") |> html_response(200) |> has_login_button?()

    refute get(conn, "http://work.athena.test/auth/login")
           |> html_response(200)
           |> has_login_button?()

    assert response(
             post_on(conn, ~p"/auth/passkey/options", %{}, "https://class.athena.test"),
             404
           ) == ""

    classroom = %{conn | remote_ip: {192, 0, 2, 200}}
    assert get(classroom, @origin <> ~p"/auth/login") |> html_response(200) |> has_login_button?()
    assert json_response(post_on(classroom, ~p"/auth/passkey/options", %{}), 200)

    direct =
      conn |> put_req_header("x-forwarded-proto", "https") |> put_req_header("origin", @origin)

    assert response(post(direct, "http://work.athena.test/auth/passkey/options", %{}), 404) == ""
  end

  test "an HTTPS-terminating trusted proxy can forward passkey requests", %{
    conn: conn
  } do
    proxy = {127, 0, 0, 2}
    Application.put_env(:athena, :login_trusted_proxies, [proxy])

    forwarded =
      %{conn | remote_ip: proxy, req_headers: [{"host", @rp} | conn.req_headers]}
      |> put_req_header("origin", @origin)
      |> put_req_header("x-forwarded-proto", "https")
      |> put_req_header("x-forwarded-for", "192.0.2.200")

    assert forwarded
           |> post("http://work.athena.test/auth/passkey/options", %{})
           |> json_response(200)
  end

  test "a registered passkey signs in immediately after 50 wrong passwords", %{conn: conn} do
    account = insert(:account, must_change_password: false)
    key = register_key(conn, account)

    for _ <- 1..50 do
      post(conn, ~p"/auth/log_in", user: %{login: account.login, password: "wrong"})
    end

    password = post(conn, ~p"/auth/log_in", user: %{login: account.login, password: @password})
    assert get_resp_header(password, "retry-after") != []

    pending = post_on(conn, ~p"/auth/passkey/options", %{})
    challenge = json_response(pending, 200)
    body = assertion(key, challenge)

    assert post_on(conn, ~p"/auth/passkey", body) |> json_response(422)
    authenticated = post_on(recycle(pending), ~p"/auth/passkey", body)

    assert json_response(authenticated, 200) == %{"redirect_to" => "/dashboard"}
    assert get_session(authenticated, :account_id) == account.id
    assert get_session(authenticated, :account_session_version) == account.session_version
    assert post_on(recycle(pending), ~p"/auth/passkey", body) |> json_response(422)
  end

  test "rejects synced registrations and an expired or reused challenge", %{conn: conn} do
    account = insert(:account)
    key = key_material()
    signed_in = init_test_session(conn, %{account_id: account.id})
    pending = registration_options(signed_in)
    challenge = json_response(pending, 200)
    synced = registration(key, challenge, 0x4D)

    assert post_on(recycle(pending), ~p"/me/passkeys", synced) |> json_response(422)

    assert post_on(recycle(pending), ~p"/me/passkeys", registration(key, challenge))
           |> json_response(422)

    expiring = registration_options(signed_in)
    expires = json_response(expiring, 200)
    cache_key = {:register, get_session(expiring, :passkey_browser), expires["request_id"]}
    {stored, state} = Cachex.get!(:passkey_challenges, cache_key)

    Cachex.put!(
      :passkey_challenges,
      cache_key,
      {%{stored | issued_at: stored.issued_at - 120}, state}
    )

    assert post_on(recycle(expiring), ~p"/me/passkeys", registration(key, expires))
           |> json_response(422)
  end

  test "rejects a wrong origin in signed data and a signature for the wrong key", %{conn: conn} do
    account = insert(:account)
    key = register_key(conn, account)

    pending = post_on(conn, ~p"/auth/passkey/options", %{})
    challenge = json_response(pending, 200)
    wrong_origin = assertion(key, challenge, origin: "https://class.athena.test")
    assert post_on(recycle(pending), ~p"/auth/passkey", wrong_origin) |> json_response(422)

    pending = post_on(conn, ~p"/auth/passkey/options", %{})
    challenge = json_response(pending, 200)
    unrelated = %{key | private: key_material().private}

    assert post_on(recycle(pending), ~p"/auth/passkey", assertion(unrelated, challenge))
           |> json_response(422)
  end

  test "rejects a signed assertion for the wrong RP or without local user verification", %{
    conn: conn
  } do
    key = register_key(conn, insert(:account))

    for opts <- [[rp: "class.athena.test"], [flags: 0x01]] do
      pending = post_on(conn, ~p"/auth/passkey/options", %{})
      challenge = json_response(pending, 200)

      assert post_on(recycle(pending), ~p"/auth/passkey", assertion(key, challenge, opts))
             |> json_response(422)
    end
  end

  test "a delayed passkey does not prevent password or either recovery method", %{conn: conn} do
    account = insert(:account)
    admin = insert(:account, role: insert(:role, permissions: ["admin"]))
    ip = conn.remote_ip
    key = register_key(conn, account)
    wrong_key = %{key | private: key_material().private}
    assert {:ok, [personal | _]} = Athena.Identity.issue_recovery_codes(account, @password, ip)

    assert {:ok, {:issued, issued, _}} =
             Athena.Identity.issue_admin_recovery_code(admin, account.id, :issue)

    for _ <- 1..3 do
      pending = post_on(conn, ~p"/auth/passkey/options", %{})
      challenge = json_response(pending, 200)

      assert post_on(recycle(pending), ~p"/auth/passkey", assertion(wrong_key, challenge))
             |> json_response(422)
    end

    pending = post_on(conn, ~p"/auth/passkey/options", %{})
    challenge = json_response(pending, 200)

    assert post_on(recycle(pending), ~p"/auth/passkey", assertion(key, challenge))
           |> json_response(429)

    assert {:ok, _} = Athena.Identity.authenticate(account.login, @password, ip)
    assert {:ok, _} = Athena.Identity.redeem_recovery_code(account.login, personal, ip)
    assert {:ok, _} = Athena.Identity.redeem_recovery_code(account.login, issued, ip, :admin)
  end

  test "blocks administrator-disabled accounts and revokes only the owner's credential", %{
    conn: conn
  } do
    account = insert(:account)
    other = insert(:account)
    key = register_key(conn, account)
    [stored] = Athena.Identity.list_passkeys(account)
    path = ~p"/me/passkeys/#{stored.id}/revoke"

    stranger = init_test_session(conn, %{account_id: other.id})
    assert response(post_on(stranger, path, %{}), 404) == ""

    assert {:ok, _} = Athena.Identity.Accounts.update_account(account, %{status: :blocked})
    pending = post_on(conn, ~p"/auth/passkey/options", %{})
    challenge = json_response(pending, 200)

    assert post_on(recycle(pending), ~p"/auth/passkey", assertion(key, challenge))
           |> json_response(422)

    assert {:ok, _} =
             Athena.Identity.Accounts.update_account(%{account | status: :blocked}, %{
               status: :active
             })

    owner = init_test_session(conn, %{account_id: account.id})
    assert redirected_to(post_on(owner, path, %{})) == ~p"/me/passkeys"
    pending = post_on(conn, ~p"/auth/passkey/options", %{})
    challenge = json_response(pending, 200)

    assert post_on(recycle(pending), ~p"/auth/passkey", assertion(key, challenge))
           |> json_response(422)
  end

  test "a passkey login preserves a forced password change", %{conn: conn} do
    account = insert(:account)
    key = register_key(conn, account)

    assert {:ok, _} =
             Athena.Identity.Accounts.update_account(account, %{must_change_password: true})

    pending = post_on(conn, ~p"/auth/passkey/options", %{})
    challenge = json_response(pending, 200)
    signed_in = post_on(recycle(pending), ~p"/auth/passkey", assertion(key, challenge))
    assert json_response(signed_in, 200) == %{"redirect_to" => "/dashboard"}

    assert redirected_to(get(recycle(signed_in), @origin <> ~p"/dashboard")) ==
             ~p"/force-password-change"
  end

  defp has_login_button?(html),
    do: html |> LazyHTML.from_document() |> LazyHTML.query("#passkey-login") |> Enum.any?()

  defp registration_options(conn) do
    post_on(conn, ~p"/me/passkeys/options", %{"name" => "Work PC", "password" => @password})
  end

  defp post_on(conn, path, params, origin \\ @origin) do
    conn |> put_req_header("origin", origin) |> post(@origin <> path, params)
  end

  defp register_key(conn, account) do
    pending = conn |> init_test_session(%{account_id: account.id}) |> registration_options()
    challenge = json_response(pending, 200)
    key = key_material()
    response = post_on(recycle(pending), ~p"/me/passkeys", registration(key, challenge))
    assert json_response(response, 200) == %{"redirect_to" => "/me/passkeys"}
    Map.put(key, :user_handle, challenge["public_key"]["user"]["id"])
  end

  defp key_material do
    {<<4, x::binary-32, y::binary-32>>, private} = :crypto.generate_key(:ecdh, :secp256r1)
    cose = CBOR.encode(%{1 => 2, 3 => -7, -1 => 1, -2 => bytes(x), -3 => bytes(y)})
    %{private: private, cose: cose, id: :crypto.strong_rand_bytes(32)}
  end

  defp registration(key, challenge, flags \\ 0x45) do
    auth_data =
      <<rp_hash()::binary, flags, 0::32, 0::128, byte_size(key.id)::16, key.id::binary,
        key.cose::binary>>

    object = CBOR.encode(%{"fmt" => "none", "attStmt" => %{}, "authData" => bytes(auth_data)})
    client = client_data("webauthn.create", challenge, @origin)

    payload(key, challenge, %{
      "clientDataJSON" => encode(client),
      "attestationObject" => encode(object)
    })
  end

  defp assertion(key, challenge, opts \\ []) do
    rp_hash = :crypto.hash(:sha256, Keyword.get(opts, :rp, @rp))
    flags = Keyword.get(opts, :flags, 0x05)
    auth_data = <<rp_hash::binary, flags, 0::32>>
    client = client_data("webauthn.get", challenge, Keyword.get(opts, :origin, @origin))

    signature =
      :crypto.sign(:ecdsa, :sha256, auth_data <> :crypto.hash(:sha256, client), [
        key.private,
        :secp256r1
      ])

    payload(key, challenge, %{
      "clientDataJSON" => encode(client),
      "authenticatorData" => encode(auth_data),
      "signature" => encode(signature),
      "userHandle" => key.user_handle
    })
  end

  defp payload(key, challenge, response) do
    %{
      "request_id" => challenge["request_id"],
      "credential" => %{"type" => "public-key", "rawId" => encode(key.id), "response" => response}
    }
  end

  defp client_data(type, challenge, origin) do
    Jason.encode!(%{
      type: type,
      challenge: challenge["public_key"]["challenge"],
      origin: origin,
      crossOrigin: false
    })
  end

  defp rp_hash, do: :crypto.hash(:sha256, @rp)
  defp bytes(data), do: %CBOR.Tag{tag: :bytes, value: data}
  defp encode(data), do: Base.url_encode64(data, padding: false)
end
