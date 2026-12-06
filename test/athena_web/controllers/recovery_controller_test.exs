defmodule AthenaWeb.RecoveryControllerTest do
  use AthenaWeb.ConnCase, async: true

  import Athena.Factory
  import Phoenix.LiveViewTest

  @password "Password123!"
  @new_password "NewPassword123!"

  test "recovery codes appear only on the generation response for the signed-in account", %{
    conn: conn
  } do
    account = insert(:account)
    other_account = insert(:account)

    assert redirected_to(
             post(conn, ~p"/me/recovery-codes", recovery: %{current_password: @password})
           ) ==
             ~p"/auth/login"

    conn = init_test_session(conn, %{account_id: account.id})
    {:ok, profile, _html} = live(conn, ~p"/me")
    assert has_element?(profile, "#issue-recovery-codes-form")

    result =
      post(conn, ~p"/me/recovery-codes",
        recovery: %{current_password: @password, account_id: other_account.id}
      )

    assert get_resp_header(result, "cache-control") == ["no-store"]

    codes =
      result
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query("#issued-recovery-codes li")

    assert Enum.count(codes) == 8

    refute has_element?(profile, "#issued-recovery-codes")
    refute Athena.Repo.get(Athena.Identity.RecoveryCodeSet, other_account.id)
  end

  test "recovery only permits a password reset and revokes existing browser sessions", %{
    conn: conn
  } do
    account = insert(:account)
    owner_conn = init_test_session(conn, %{account_id: account.id})
    {:ok, profile, _html} = live(owner_conn, ~p"/me")
    ip = {192, 0, 2, 22}
    assert {:ok, [code | _]} = Athena.Identity.issue_recovery_codes(account, @password, ip)

    recovering =
      post(conn, ~p"/auth/recovery", recovery: %{login: account.login, recovery_code: code})

    assert redirected_to(recovering) == ~p"/auth/recovery/password"
    refute get_session(recovering, :account_id)

    grant = get_session(recovering, :password_reset_token)
    recovering = recycle(recovering)
    unauthorized = get(recovering, ~p"/me")
    assert redirected_to(unauthorized) == ~p"/auth/login"

    result =
      post(recovering, ~p"/auth/recovery/password",
        recovery: %{password: @new_password, password_confirmation: "mismatch"}
      )

    assert redirected_to(result) == ~p"/auth/recovery/password"
    assert get_session(result, :password_reset_token) == grant

    result =
      post(recycle(result), ~p"/auth/recovery/password",
        recovery: %{password: @new_password, password_confirmation: @new_password}
      )

    assert redirected_to(result) == ~p"/auth/login"
    refute get_session(result, :password_reset_token)
    refute get_session(result, :account_id)
    assert_redirect(profile, ~p"/auth/login")

    assert redirected_to(get(owner_conn, ~p"/me")) == ~p"/auth/login"

    signed_in =
      post(conn, ~p"/auth/log_in", user: %{login: account.login, password: @new_password})

    assert redirected_to(signed_in) == ~p"/dashboard"
    assert get_session(signed_in, :account_session_version) == 1
  end

  test "an admin issues a code only after confirming the user's identity", %{conn: conn} do
    target = insert(:account)
    admin = insert(:account, role: insert(:role, permissions: ["admin"]))
    editor = insert(:account, role: insert(:role, permissions: ["users.read", "users.update"]))
    path = ~p"/admin/users/#{target.id}/recovery-code"
    admin_conn = init_test_session(conn, %{account_id: admin.id})
    editor_conn = init_test_session(conn, %{account_id: editor.id})

    assert redirected_to(
             post(editor_conn, path, admin_recovery: %{operation: "issue", confirmed: "yes"})
           ) ==
             ~p"/admin/users"

    assert redirected_to(post(admin_conn, path, admin_recovery: %{operation: "issue"})) == path

    result = post(admin_conn, path, admin_recovery: %{operation: "issue", confirmed: "yes"})
    assert get_resp_header(result, "cache-control") == ["no-store"]

    code =
      result
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query("#admin-recovery-code")
      |> LazyHTML.text()
      |> String.trim()

    recovery =
      post(conn, ~p"/auth/recovery",
        recovery: %{login: target.login, recovery_code: code, method: "admin"}
      )

    assert redirected_to(recovery) == ~p"/auth/recovery/password"
    refute get_session(recovery, :account_id)
  end
end
