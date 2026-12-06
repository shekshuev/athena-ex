defmodule Athena.Identity.AdminRecoveryCodesTest do
  use Athena.DataCase, async: true

  import Athena.Factory
  alias Athena.Identity
  alias Athena.Identity.AdminRecoveryCode

  @ip {192, 0, 2, 25}
  @password "Password123!"
  @replacement "ResetPassword123!"

  setup do
    role = insert(:role, permissions: ["admin"])
    %{admin: insert(:account, role: role), admin_role: role, target: insert(:account)}
  end

  test "only an active admin can issue a code for another eligible account", ctx do
    editor = insert(:account, role: insert(:role, permissions: ["users.read", "users.update"]))
    blocked = insert(:account, status: :blocked)

    assert {:error, :forbidden} = Identity.review_admin_recovery(editor, ctx.target.id)

    assert {:error, :forbidden} =
             Identity.issue_admin_recovery_code(editor, ctx.target.id, :issue)

    assert {:error, :forbidden} =
             Identity.issue_admin_recovery_code(ctx.admin, ctx.admin.id, :issue)

    assert {:error, :forbidden} =
             Identity.issue_admin_recovery_code(ctx.admin, blocked.id, :issue)

    ctx.admin |> Ecto.Changeset.change(role_id: editor.role_id) |> Repo.update!()

    assert {:error, :forbidden} =
             Identity.issue_admin_recovery_code(ctx.admin, ctx.target.id, :issue)
  end

  test "reissuing revokes the previous code and any password reset it authorized", ctx do
    first = issue_code(ctx)
    second = issue_code(ctx)

    assert {:error, :invalid_credentials} =
             Identity.redeem_recovery_code(ctx.target.login, first, @ip, :admin)

    assert {:ok, token} = Identity.redeem_recovery_code(ctx.target.login, second, @ip, :admin)
    third = issue_code(ctx)

    assert {:error, :invalid_credentials} = Identity.recover_password(token, @replacement)
    assert {:ok, _token} = Identity.redeem_recovery_code(ctx.target.login, third, @ip, :admin)
  end

  test "codes expire after 15 minutes and only digests are stored", ctx do
    code = issue_code(ctx)
    stored = Repo.get!(AdminRecoveryCode, ctx.target.id)
    assert DateTime.diff(stored.code_expires_at, DateTime.utc_now()) in 898..900
    assert byte_size(stored.code_digest) == 32

    stored
    |> Ecto.Changeset.change(code_expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    |> Repo.update!()

    assert {:error, :invalid_credentials} =
             Identity.redeem_recovery_code(ctx.target.login, code, @ip, :admin)
  end

  test "code redemption is one-time, and the admin, personal and password limits are separate",
       ctx do
    code = issue_code(ctx)
    assert {:ok, [personal | _]} = Identity.issue_recovery_codes(ctx.target, @password, @ip)

    for _ <- 1..3 do
      assert {:error, :invalid_credentials} =
               Identity.redeem_recovery_code(ctx.target.login, "invalid", @ip, :admin)
    end

    assert {:error, {:rate_limited, _}} =
             Identity.redeem_recovery_code(ctx.target.login, code, @ip, :admin)

    assert {:ok, personal_token} = Identity.redeem_recovery_code(ctx.target.login, personal, @ip)
    assert {:ok, _} = Identity.authenticate(ctx.target.login, @password, @ip)

    other_ip = {192, 0, 2, 26}
    assert {:ok, token} = Identity.redeem_recovery_code(ctx.target.login, code, other_ip, :admin)

    assert {:error, :invalid_credentials} =
             Identity.redeem_recovery_code(ctx.target.login, code, other_ip, :admin)

    assert {:ok, account} = Identity.recover_password(token, @replacement)
    assert account.session_version == 1
    assert {:error, :not_found} = Identity.get_session_account(account.id, 0, [])
    assert {:error, :invalid_credentials} = Identity.recover_password(personal_token, @password)
    assert {:ok, _} = Identity.authenticate(ctx.target.login, @replacement, @ip)
  end

  test "an admin target requires a request and approval by a different active admin", ctx do
    target = insert(:account, role: ctx.admin_role)
    approver = insert(:account, role: ctx.admin_role)

    assert {:error, :stale_request} =
             Identity.issue_admin_recovery_code(ctx.admin, target.id, :issue)

    assert {:ok, :requested} = Identity.issue_admin_recovery_code(ctx.admin, target.id, :request)
    assert {:ok, %{operation: :pending}} = Identity.review_admin_recovery(ctx.admin, target.id)

    assert {:ok, %{operation: {:approve, id}}} =
             Identity.review_admin_recovery(approver, target.id)

    assert {:error, :stale_request} =
             Identity.issue_admin_recovery_code(ctx.admin, target.id, {:approve, id})

    assert {:ok, {:approved, code, _, requester}} =
             Identity.issue_admin_recovery_code(approver, target.id, {:approve, id})

    assert requester == ctx.admin.id
    assert {:ok, token} = Identity.redeem_recovery_code(target.login, code, @ip, :admin)
    assert {:ok, _} = Identity.recover_password(token, @replacement)
  end

  test "a promotion after redemption prevents an unapproved reset", ctx do
    code = issue_code(ctx)
    assert {:ok, token} = Identity.redeem_recovery_code(ctx.target.login, code, @ip, :admin)
    ctx.target |> Ecto.Changeset.change(role_id: ctx.admin_role.id) |> Repo.update!()
    assert {:error, :invalid_credentials} = Identity.recover_password(token, @replacement)
  end

  defp issue_code(ctx) do
    assert {:ok, {:issued, code, _}} =
             Identity.issue_admin_recovery_code(ctx.admin, ctx.target.id, :issue)

    code
  end
end
