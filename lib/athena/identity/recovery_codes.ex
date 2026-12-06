defmodule Athena.Identity.RecoveryCodes do
  @moduledoc false

  import Ecto.Query
  alias Athena.{Audit, Repo}
  alias Athena.Identity.{Account, Acl, LoginThrottle, RecoveryCodeSet, Role}

  @code_count 8
  @reset_lifetime_seconds 600

  @spec issue(Account.t(), binary(), :inet.ip_address()) ::
          {:ok, [binary()]} | {:error, :invalid_credentials | {:rate_limited, pos_integer()}}
  def issue(%Account{} = user, current_password, ip) do
    with :ok <- LoginThrottle.reserve(user.login, ip),
         true <- Argon2.verify_pass(current_password, user.password_hash),
         {:ok, codes} <- Repo.transact(fn -> replace_set(user) end) do
      LoginThrottle.reset(user.login, ip)
      Audit.event("account.recovery_codes_issued", account_id: user.id)
      {:ok, codes}
    else
      false -> invalid_credentials()
      {:error, _} = error -> error
    end
  end

  @spec redeem(binary(), binary(), :inet.ip_address()) ::
          {:ok, binary()} | {:error, :invalid_credentials | {:rate_limited, pos_integer()}}
  def redeem(login, code, ip) do
    with :ok <- LoginThrottle.reserve_recovery(login, ip),
         true <- valid_login?(login),
         {:ok, digest} <- code_digest(code),
         {:ok, {account_id, token}} <- Repo.transact(fn -> consume_code(login, digest) end) do
      Audit.event("account.recovery_code_redeemed", account_id: account_id)
      {:ok, token}
    else
      false -> invalid_credentials()
      {:error, _} = error -> error
    end
  end

  @spec reset_password(binary(), binary()) ::
          {:ok, Account.t()} | {:error, :invalid_credentials | Ecto.Changeset.t()}
  def reset_password(token, password) do
    digest = hash(token)

    with {:ok, account} <- Repo.transact(fn -> finish_reset(digest, password) end) do
      Cachex.del(:account_cache, account.id)
      Phoenix.PubSub.broadcast(Athena.PubSub, "account_updates:#{account.id}", :sessions_revoked)
      Audit.event("account.password_recovered", account_id: account.id)
      {:ok, account}
    end
  end

  defp replace_set(user) do
    with %Account{session_version: version, password_hash: password_hash} = account <-
           lock_account(:id, user.id),
         true <- version == user.session_version and password_hash == user.password_hash,
         true <- can_recover?(account) and not account.must_change_password do
      secrets = for _ <- 1..@code_count, do: :crypto.strong_rand_bytes(10)

      fields = %{
        account_id: account.id,
        code_digests: Enum.map(secrets, &hash/1),
        reset_digest: nil,
        reset_expires_at: nil
      }

      Repo.insert_all(RecoveryCodeSet, [fields],
        conflict_target: :account_id,
        on_conflict: {:replace, [:code_digests, :reset_digest, :reset_expires_at]}
      )

      {:ok, Enum.map(secrets, &format_code/1)}
    else
      _ -> invalid_credentials()
    end
  end

  defp consume_code(login, digest) do
    with %Account{} = account <- lock_account(:login, login),
         true <- can_recover?(account),
         %RecoveryCodeSet{code_digests: digests} = codes <- Repo.get(RecoveryCodeSet, account.id),
         true <- digest in digests do
      token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

      codes
      |> Ecto.Changeset.change(
        code_digests: List.delete(digests, digest),
        reset_digest: hash(token),
        reset_expires_at: DateTime.add(DateTime.utc_now(:second), @reset_lifetime_seconds)
      )
      |> Repo.update!()

      {:ok, {account.id, token}}
    else
      _ -> invalid_credentials()
    end
  end

  defp finish_reset(digest, password) do
    with %RecoveryCodeSet{account_id: account_id} <-
           Repo.get_by(RecoveryCodeSet, reset_digest: digest),
         %Account{} = account <- lock_account(:id, account_id),
         true <- can_recover?(account),
         %RecoveryCodeSet{reset_digest: ^digest, reset_expires_at: expiry} = codes <-
           Repo.get(RecoveryCodeSet, account_id),
         :gt <- DateTime.compare(expiry, DateTime.utc_now()),
         {:ok, updated} <- update_password(account, password) do
      codes
      |> Ecto.Changeset.change(reset_digest: nil, reset_expires_at: nil)
      |> Repo.update!()

      {:ok, updated}
    else
      {:error, %Ecto.Changeset{}} = error -> error
      _ -> invalid_credentials()
    end
  end

  defp update_password(account, password) do
    account
    |> Account.force_password_changeset(%{password: password})
    |> Ecto.Changeset.put_change(:session_version, account.session_version + 1)
    |> Repo.update()
  end

  # Take the account lock before writing its codes or validating a reset token.
  # The role lock keeps a concurrent permission edit from permitting recovery for an admin.
  defp lock_account(field, value) do
    Account
    |> where([a], field(a, ^field) == ^value and is_nil(a.deleted_at))
    |> lock("FOR UPDATE")
    |> Repo.one()
    |> Repo.preload(role: from(r in Role, lock: "FOR SHARE"))
  end

  defp can_recover?(account) do
    active?(account) and not Acl.can?(account, "admin")
  end

  defp active?(%Account{status: :active}), do: true

  defp active?(%Account{status: :temporary_blocked, blocked_until: %DateTime{} = until}) do
    DateTime.compare(until, DateTime.utc_now()) != :gt
  end

  defp active?(_account), do: false

  defp valid_login?(login) do
    byte_size(login) <= 50 and Regex.match?(Account.login_regex(), login)
  end

  defp format_code(secret) do
    <<a::binary-4, b::binary-4, c::binary-4, d::binary-4>> = Base.encode32(secret, padding: false)
    Enum.join([a, b, c, d], "-")
  end

  defp code_digest(code) when byte_size(code) <= 32 do
    code = code |> String.replace(~r/[-\s]/, "") |> String.upcase()

    case Base.decode32(code, padding: false) do
      {:ok, <<secret::binary-10>>} -> {:ok, hash(secret)}
      _ -> invalid_credentials()
    end
  end

  defp code_digest(_code), do: invalid_credentials()
  defp hash(value), do: :crypto.hash(:sha256, value)
  defp invalid_credentials, do: {:error, :invalid_credentials}
end
