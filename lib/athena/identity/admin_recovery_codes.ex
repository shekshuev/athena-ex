defmodule Athena.Identity.AdminRecoveryCodes do
  @moduledoc false

  import Ecto.Query
  alias Athena.{Audit, Repo}
  alias Athena.Identity.{Account, Acl, AdminRecoveryCode, RecoveryCodes, Role}

  @code_lifetime :timer.minutes(15) |> div(1000)

  def review(%Account{} = actor, target_id) do
    with {:ok, target_id} <- target_id(actor, target_id),
         true <- authorized?(load_account(actor.id), actor),
         %Account{} = target <- load_account(target_id),
         true <- RecoveryCodes.active?(target) do
      code = Repo.get(AdminRecoveryCode, target.id)
      {:ok, %{target: target, operation: operation(actor, target, code)}}
    else
      _ -> {:error, :forbidden}
    end
  end

  def issue(%Account{} = actor, target_id, operation) do
    with {:ok, target_id} <- target_id(actor, target_id),
         {:ok, outcome} <- Repo.transact(fn -> perform(actor, target_id, operation) end) do
      audit(outcome, target_id, actor.id)
      {:ok, outcome}
    else
      :error -> {:error, :forbidden}
      {:error, _} = error -> error
    end
  end

  defp target_id(actor, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         false <- actor.id == id do
      {:ok, id}
    else
      _ -> :error
    end
  end

  defp load_account(id) do
    Repo.one(from(a in Account, where: a.id == ^id and is_nil(a.deleted_at), preload: [:role]))
  end

  defp authorized?(%Account{} = current, actor) do
    current.session_version == actor.session_version and active_admin?(current)
  end

  defp authorized?(_current, _actor), do: false

  defp active_admin?(%Account{status: :active, must_change_password: false} = account),
    do: Acl.can?(account, "admin")

  defp active_admin?(_account), do: false

  defp operation(actor, target, code) do
    cond do
      not Acl.can?(target, "admin") -> :issue
      not pending?(code) -> :request
      code.requested_by_id == actor.id -> :pending
      active_admin?(load_account(code.requested_by_id)) -> {:approve, code.request_id}
      true -> :request
    end
  end

  defp perform(actor, target_id, operation) do
    proposed = Repo.get(AdminRecoveryCode, target_id)
    requester_id = proposed && proposed.requested_by_id
    accounts = lock_accounts([actor.id, target_id, requester_id])

    with true <- authorized?(accounts[actor.id], actor),
         %Account{} = target <- accounts[target_id],
         true <- RecoveryCodes.active?(target) do
      current = Repo.get(AdminRecoveryCode, target_id)
      requester = current && accounts[current.requested_by_id]

      if (operation != :issue and current) && current.requested_by_id != requester_id do
        {:error, :stale_request}
      else
        apply_operation(operation, actor.id, target, current, requester)
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  # Take account locks in ID order, including for two admins acting on each
  # other's accounts. Account locks also serialize against redemption and reset.
  defp lock_accounts(ids) do
    ids = Enum.reject(ids, &is_nil/1)

    Repo.all(
      from(a in Account,
        where: a.id in ^ids and is_nil(a.deleted_at),
        order_by: a.id,
        lock: "FOR UPDATE"
      )
    )
    |> Repo.preload(role: from(r in Role, lock: "FOR SHARE"))
    |> Map.new(&{&1.id, &1})
  end

  defp apply_operation(:issue, actor_id, target, _current, _requester) do
    if Acl.can?(target, "admin") do
      {:error, :stale_request}
    else
      {code, digest} = RecoveryCodes.new_code()
      replace(target.id, actor_id, digest)
      {:ok, {:issued, code, target.login}}
    end
  end

  defp apply_operation(:request, actor_id, target, current, requester) do
    cond do
      not Acl.can?(target, "admin") ->
        {:error, :stale_request}

      pending?(current) and active_admin?(requester) ->
        {:error, :stale_request}

      true ->
        replace(target.id, actor_id, nil)
        {:ok, :requested}
    end
  end

  defp apply_operation({:approve, request_id}, actor_id, target, current, requester) do
    if Acl.can?(target, "admin") and pending?(current) and current.request_id == request_id and
         current.requested_by_id != actor_id and active_admin?(requester) do
      {code, digest} = RecoveryCodes.new_code()

      current
      |> Ecto.Changeset.change(
        approved_by_id: actor_id,
        code_digest: digest,
        code_expires_at: expiry()
      )
      |> Repo.update!()

      {:ok, {:approved, code, target.login, current.requested_by_id}}
    else
      {:error, :stale_request}
    end
  end

  defp apply_operation(_operation, _actor_id, _target, _current, _requester),
    do: {:error, :stale_request}

  defp pending?(%AdminRecoveryCode{
         approved_by_id: nil,
         code_digest: nil,
         reset_digest: nil,
         code_expires_at: expires_at
       }),
       do: DateTime.after?(expires_at, DateTime.utc_now())

  defp pending?(_code), do: false

  defp replace(account_id, actor_id, digest) do
    fields = %{
      account_id: account_id,
      request_id: Ecto.UUID.generate(),
      requested_by_id: actor_id,
      approved_by_id: nil,
      code_digest: digest,
      code_expires_at: expiry(),
      reset_digest: nil,
      reset_expires_at: nil
    }

    Repo.insert_all(AdminRecoveryCode, [fields],
      conflict_target: :account_id,
      on_conflict: {:replace_all_except, [:account_id]}
    )
  end

  defp expiry, do: DateTime.add(DateTime.utc_now(:second), @code_lifetime)

  defp audit(:requested, account_id, actor_id) do
    Audit.event("account.admin_recovery_requested", account_id: account_id, by: actor_id)
  end

  defp audit({:issued, _code, _login}, account_id, actor_id) do
    Audit.event("account.admin_recovery_code_issued", account_id: account_id, by: actor_id)
  end

  defp audit({:approved, _code, _login, requester_id}, account_id, actor_id) do
    Audit.event("account.admin_recovery_code_issued",
      account_id: account_id,
      by: actor_id,
      requested_by: requester_id
    )
  end
end
