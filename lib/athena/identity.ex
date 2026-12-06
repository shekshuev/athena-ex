defmodule Athena.Identity do
  @moduledoc """
  Public API for Identity module
  """

  alias Athena.Identity.{Accounts, Roles, Account, Acl, AdminRecoveryCodes, RecoveryCodes}

  defdelegate audit_storage_links(), to: Athena.Identity.Profiles

  defdelegate list_accounts(user, params \\ %{}, opts \\ []), to: Accounts
  defdelegate get_account(id, opts \\ []), to: Accounts
  defdelegate get_session_account(id, version, opts), to: Accounts
  defdelegate get_account_by_login(login), to: Accounts
  defdelegate authenticate(login, password, remote_ip \\ nil), to: Accounts
  defdelegate unblock_expired_accounts(), to: Accounts
  defdelegate register_admin_user(user, account_attrs, profile_attrs), to: Accounts
  defdelegate update_admin_user(user, account, account_attrs, profile_attrs), to: Accounts
  defdelegate clear_cache(), to: Accounts
  defdelegate issue_recovery_codes(user, password, ip), to: RecoveryCodes, as: :issue

  defdelegate redeem_recovery_code(login, recovery_code, ip, method \\ :personal),
    to: RecoveryCodes,
    as: :redeem

  defdelegate recover_password(token, password), to: RecoveryCodes, as: :reset_password
  defdelegate list_passkeys(user), to: Athena.Identity.Passkeys, as: :list

  defdelegate start_passkey_registration(user, password, name, browser, ip, config),
    to: Athena.Identity.Passkeys,
    as: :start_registration

  defdelegate finish_passkey_registration(user, browser, params),
    to: Athena.Identity.Passkeys,
    as: :finish_registration

  defdelegate start_passkey_login(browser, ip, config),
    to: Athena.Identity.Passkeys,
    as: :start_login

  defdelegate finish_passkey_login(browser, ip, params),
    to: Athena.Identity.Passkeys,
    as: :finish_login

  defdelegate revoke_passkey(user, id), to: Athena.Identity.Passkeys, as: :revoke
  defdelegate review_admin_recovery(user, target_id), to: AdminRecoveryCodes, as: :review

  defdelegate issue_admin_recovery_code(user, target_id, operation),
    to: AdminRecoveryCodes,
    as: :issue

  def soft_delete_account(account) do
    Accounts.soft_delete_account(account)
    |> notify_subscribers()
  end

  defp notify_subscribers({:ok, %Account{} = account} = result) do
    Phoenix.PubSub.broadcast(Athena.PubSub, "identity:events", {:account_deleted, account.id})
    result
  end

  defp notify_subscribers(result), do: result

  defdelegate login_regex(), to: Account
  defdelegate password_regex(), to: Account
  defdelegate get_accounts_map(ids), to: Accounts
  defdelegate search_accounts_by_login(user, query, limit), to: Accounts
  defdelegate search_account_ids_by_login(query, limit \\ 10), to: Accounts
  defdelegate search_messageable_accounts(user, query, limit \\ 10, scope \\ :all), to: Accounts
  defdelegate search_addable_cohort_accounts(cohort_id, query, limit \\ 10), to: Accounts
  defdelegate touch_last_seen(account_id), to: Accounts
  defdelegate display_name(account), to: Accounts
  defdelegate force_change_password(account, attrs), to: Accounts
  defdelegate change_password(account, old_password, new_password), to: Accounts
  defdelegate update_own_profile(account, profile_attrs), to: Accounts
  defdelegate get_account_ids_by_login_or_name(query), to: Accounts
  defdelegate get_account_ids_by_cohort(cohort_id), to: Accounts

  defdelegate list_all_roles(user), to: Roles
  defdelegate get_role(user, id), to: Roles
  defdelegate get_role_by_name(name), to: Roles

  defdelegate can?(user, permission, resource \\ nil), to: Acl
  defdelegate can_any?(user, permissions), to: Acl
  defdelegate scope_query(query, user, permission), to: Acl
end
