defmodule Athena.Identity.Passkeys do
  @moduledoc false

  import Ecto.Query
  alias Athena.{Audit, Repo}
  alias Athena.Identity.{Account, Accounts, LoginThrottle, Passkey, RecoveryCodes}

  @cache :passkey_challenges
  @challenge_seconds 120
  @algorithms [-7, -257]
  @max_keys 10

  def child_spec(_opts), do: Supervisor.child_spec({Cachex, name: @cache}, id: @cache)

  def list(%Account{id: id}) do
    Repo.all(
      from(k in Passkey,
        where: k.account_id == ^id,
        order_by: [desc: k.inserted_at, asc: k.id],
        select: map(k, [:id, :name, :last_used_at])
      )
    )
  end

  def start_registration(%Account{} = user, password, name, browser, ip, config) do
    name = String.trim(name)

    with true <- String.length(name) in 1..80,
         {:ok, %Account{id: id, session_version: version, must_change_password: false} = account} <-
           Accounts.authenticate(user.login, password, ip),
         true <- id == user.id and version == user.session_version and is_nil(account.deleted_at) do
      challenge =
        Wax.new_registration_challenge(
          challenge_options(config) ++ [attestation: "none", trusted_attestation_types: [:none]]
        )

      put_challenge(
        :register,
        browser,
        challenge,
        {account, name},
        registration_options(account, challenge)
      )
    else
      {:error, {:rate_limited, _}} = error -> error
      _ -> invalid()
    end
  end

  def finish_registration(%Account{} = user, browser, %{"request_id" => id, "credential" => data}) do
    with {:ok, {challenge, {account, name}}} <- take_challenge(:register, browser, id),
         true <- account.id == user.id and account.session_version == user.session_version,
         {:ok, %{credential_id: credential_id, credential_public_key: key}, sign_count} <-
           verify_registration(data, challenge),
         {:ok, passkey} <-
           Repo.transact(fn -> insert_passkey(account, name, credential_id, key, sign_count) end) do
      Audit.event("account.passkey_registered", account_id: user.id, passkey_id: passkey.id)
      {:ok, passkey.id}
    else
      _ -> invalid()
    end
  end

  def finish_registration(_user, _browser, _params), do: invalid()

  def start_login(browser, ip, config) do
    with :ok <- LoginThrottle.reserve_passkey(:options, browser, ip) do
      challenge = Wax.new_authentication_challenge(challenge_options(config))

      options = %{
        challenge: encode(challenge.bytes),
        rpId: challenge.rp_id,
        userVerification: "required",
        timeout: :timer.seconds(@challenge_seconds),
        hints: ["client-device"]
      }

      put_challenge(:login, browser, challenge, nil, options)
    end
  end

  def finish_login(browser, ip, %{"request_id" => id, "credential" => data}) do
    with {:ok, {challenge, nil}} <- take_challenge(:login, browser, id),
         {:ok, assertion} <- parse_assertion(data),
         :ok <- LoginThrottle.reserve_passkey(:assertion, assertion.credential_id, ip),
         {:ok, {account, passkey_id}} <-
           Repo.transact(fn -> authenticate_passkey(assertion, challenge) end) do
      Audit.event("auth.passkey_login_succeeded", account_id: account.id, passkey_id: passkey_id)
      {:ok, account}
    else
      {:error, {:rate_limited, _}} = error -> error
      _ -> invalid()
    end
  end

  def finish_login(_browser, _ip, _params), do: invalid()

  def revoke(%Account{} = user, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, :revoked} <- Repo.transact(fn -> delete_passkey(user, id) end) do
      Audit.event("account.passkey_revoked", account_id: user.id, passkey_id: id)
      :ok
    else
      _ -> invalid()
    end
  end

  defp challenge_options(config) do
    [
      origin: config.origin,
      rp_id: config.rp_id,
      user_verification: "required",
      timeout: @challenge_seconds
    ]
  end

  defp registration_options(account, challenge) do
    handle = account.id |> Ecto.UUID.dump!() |> encode()

    credentials =
      Repo.all(from(k in Passkey, where: k.account_id == ^account.id, select: k.credential_id))

    %{
      challenge: encode(challenge.bytes),
      rp: %{id: challenge.rp_id, name: "Athena"},
      user: %{id: handle, name: account.login, displayName: account.login},
      pubKeyCredParams: Enum.map(@algorithms, &%{type: "public-key", alg: &1}),
      excludeCredentials: Enum.map(credentials, &%{type: "public-key", id: encode(&1)}),
      authenticatorSelection: %{
        authenticatorAttachment: "platform",
        residentKey: "required",
        requireResidentKey: true,
        userVerification: "required"
      },
      attestation: "none",
      timeout: :timer.seconds(@challenge_seconds),
      hints: ["client-device"]
    }
  end

  defp put_challenge(operation, browser, challenge, state, options) do
    id = :crypto.strong_rand_bytes(24) |> encode()
    key = {operation, browser, id}

    case Cachex.put(@cache, key, {challenge, state}, expire: :timer.seconds(@challenge_seconds)) do
      {:ok, true} -> {:ok, %{request_id: id, public_key: options}}
      _ -> invalid()
    end
  end

  defp take_challenge(operation, browser, id)
       when is_binary(browser) and is_binary(id) and byte_size(id) == 32 do
    case Cachex.take(@cache, {operation, browser, id}) do
      {:ok, {%Wax.Challenge{}, _} = data} -> {:ok, data}
      _ -> invalid()
    end
  end

  defp take_challenge(_operation, _browser, _id), do: invalid()

  defp verify_registration(
         %{"response" => response, "rawId" => raw_id, "type" => "public-key"},
         challenge
       )
       when is_map(response) do
    with {:ok, id} <- decode(raw_id, 1400),
         {:ok, object} <- decode(response["attestationObject"], 24_000),
         {:ok, client} <- client_data(response["clientDataJSON"]),
         {:ok,
          {%{
             attested_credential_data:
               %{credential_id: ^id, credential_public_key: key} = attested
           } = auth, _}} <-
           Wax.register(object, client, challenge),
         true <- device_bound?(auth) and supported_key?(key) do
      {:ok, attested, auth.sign_count}
    else
      _ -> invalid()
    end
  rescue
    _error -> invalid()
  end

  defp verify_registration(_data, _challenge), do: invalid()

  defp supported_key?(%{1 => 2, 3 => -7, -1 => 1, -2 => <<_::256>>, -3 => <<_::256>>}), do: true

  defp supported_key?(%{1 => 3, 3 => -257, -1 => n, -2 => e}),
    do: is_binary(n) and byte_size(n) in 256..512 and is_binary(e) and byte_size(e) in 1..4

  defp supported_key?(_key), do: false

  defp parse_assertion(%{"response" => response, "rawId" => raw_id, "type" => "public-key"})
       when is_map(response) do
    with {:ok, id} <- decode(raw_id, 1400),
         {:ok, <<handle::binary-size(16)>>} <- decode(response["userHandle"], 24),
         {:ok, account_id} <- Ecto.UUID.load(handle),
         {:ok, auth_data} <- decode(response["authenticatorData"], 8192),
         {:ok, signature} <- decode(response["signature"], 1024),
         {:ok, client} <- client_data(response["clientDataJSON"]) do
      {:ok,
       %{
         credential_id: id,
         account_id: account_id,
         auth_data: auth_data,
         signature: signature,
         client: client
       }}
    else
      _ -> invalid()
    end
  end

  defp parse_assertion(_data), do: invalid()

  defp authenticate_passkey(assertion, challenge) do
    with %Account{} = account <- lock_account(assertion.account_id),
         true <- RecoveryCodes.active?(account),
         %Passkey{} = passkey <-
           Repo.get_by(Passkey, account_id: account.id, credential_id: assertion.credential_id),
         {:ok, auth} <- verify_assertion(assertion, challenge, passkey),
         true <- device_bound?(auth) and valid_counter?(passkey.sign_count, auth.sign_count),
         {:ok, account} <- activate_expired_block(account) do
      passkey
      |> Ecto.Changeset.change(
        sign_count: auth.sign_count,
        last_used_at: DateTime.utc_now(:second)
      )
      |> Repo.update!()

      {:ok, {account, passkey.id}}
    else
      _ -> invalid()
    end
  end

  defp verify_assertion(assertion, challenge, passkey) do
    key = :erlang.binary_to_term(passkey.public_key, [:safe])

    Wax.authenticate(
      assertion.credential_id,
      assertion.auth_data,
      assertion.signature,
      assertion.client,
      challenge,
      [{passkey.credential_id, key}]
    )
  rescue
    _error -> invalid()
  end

  defp client_data(value) do
    with {:ok, raw} <- decode(value, 5500),
         {:ok, %{} = data} <- Jason.decode(raw),
         false <- Map.get(data, "crossOrigin", false),
         false <- Map.has_key?(data, "topOrigin") do
      {:ok, raw}
    else
      _ -> invalid()
    end
  end

  defp device_bound?(auth),
    do: not auth.flag_backup_eligible and not auth.flag_credential_backed_up

  defp valid_counter?(0, 0), do: true
  defp valid_counter?(old, new), do: new > old

  defp activate_expired_block(%Account{status: :temporary_blocked} = account),
    do: Accounts.update_account(account, %{status: :active})

  defp activate_expired_block(account), do: {:ok, account}

  defp insert_passkey(user, name, id, key, count) do
    with %Account{status: :active, must_change_password: false} = current <- lock_account(user.id),
         true <-
           current.session_version == user.session_version and
             current.password_hash == user.password_hash,
         true <-
           Repo.aggregate(from(k in Passkey, where: k.account_id == ^user.id), :count) < @max_keys do
      %Passkey{
        account_id: user.id,
        credential_id: id,
        public_key: :erlang.term_to_binary(key),
        name: name,
        sign_count: count
      }
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint(:credential_id)
      |> Repo.insert()
    else
      _ -> invalid()
    end
  end

  defp delete_passkey(user, id) do
    with %Account{status: :active, must_change_password: false, session_version: version} <-
           lock_account(user.id),
         true <- version == user.session_version,
         {1, _} <-
           Repo.delete_all(from(k in Passkey, where: k.id == ^id and k.account_id == ^user.id)) do
      {:ok, :revoked}
    else
      _ -> invalid()
    end
  end

  defp lock_account(id) do
    Repo.one(from(a in Account, where: a.id == ^id and is_nil(a.deleted_at), lock: "FOR UPDATE"))
  end

  defp encode(bytes), do: Base.url_encode64(bytes, padding: false)

  defp decode(value, limit) when is_binary(value) and byte_size(value) in 1..limit//1,
    do: Base.url_decode64(value, padding: false)

  defp decode(_value, _limit), do: :error
  defp invalid, do: {:error, :invalid_passkey}
end
