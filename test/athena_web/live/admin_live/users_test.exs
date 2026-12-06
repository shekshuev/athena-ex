defmodule AthenaWeb.AdminLive.UsersTest do
  use AthenaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  import Athena.Factory

  setup %{conn: conn} do
    role =
      insert(:role,
        permissions: ["admin", "users.read", "users.create", "users.update", "users.delete"]
      )

    admin = insert(:account, role: role)
    conn = init_test_session(conn, %{"account_id" => admin.id})
    %{conn: conn, admin: admin}
  end

  describe "Users page (Index)" do
    test "shows the recovery menu and identity confirmation only to admins", %{conn: conn} do
      target = insert(:account)
      editor = insert(:account, role: insert(:role, permissions: ["users.read", "users.update"]))
      editor_conn = init_test_session(build_conn(), %{account_id: editor.id})

      {:ok, view, _} = live(conn, ~p"/admin/users")
      assert has_element?(view, "#user-actions-#{target.id}")
      {:ok, review, _} = live(conn, ~p"/admin/users/#{target.id}/recovery-code")
      assert has_element?(review, "#admin-recovery-form input[name='admin_recovery[confirmed]']")

      {:ok, limited, _} = live(editor_conn, ~p"/admin/users")
      refute has_element?(limited, "#user-actions-#{target.id}")
    end

    test "renders the users list", %{conn: conn, admin: admin} do
      {:ok, _lv, html} = live(conn, ~p"/admin/users")

      assert html =~ "Users"
      assert html =~ "Create User"
      assert html =~ admin.login
    end

    test "handles search functionality and maintains params", %{conn: conn} do
      insert(:account, login: "editor_dude")
      insert(:account, login: "viewer_bro")

      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      html =
        lv
        |> form("form[phx-change='update_filters']", %{"search" => "editor"})
        |> render_change()

      assert html =~ "editor_dude"
      refute html =~ "viewer_bro"

      assert_patched(
        lv,
        ~p"/admin/users?order_by[]=inserted_at&order_directions[]=desc&page=1&page_size=10&search=editor"
      )
    end

    test "search also matches profile name (ФИО), not just login", %{conn: conn} do
      account = insert(:account, login: "unrelated_login_123")
      insert(:profile, owner: account, first_name: "Иван", last_name: "Петров")
      insert(:account, login: "someone_else")

      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      html =
        lv
        |> form("form[phx-change='update_filters']", %{"search" => "Петров"})
        |> render_change()

      assert html =~ "unrelated_login_123"
      refute html =~ "someone_else"
    end

    test "filters by cohort membership", %{conn: conn} do
      cohort = insert(:cohort, name: "Autumn Cohort")
      member = insert(:account, login: "cohort_member")
      insert(:cohort_membership, account_id: member.id, cohort_id: cohort.id)
      insert(:account, login: "not_in_cohort")

      {:ok, lv, html} = live(conn, ~p"/admin/users")
      assert html =~ "Autumn Cohort"

      html =
        lv
        |> form("form[phx-change='update_filters']", %{"cohort_id" => cohort.id})
        |> render_change()

      assert html =~ "cohort_member"
      refute html =~ "not_in_cohort"
    end

    test "combines search and cohort filter (intersection)", %{conn: conn} do
      cohort = insert(:cohort)
      other_cohort = insert(:cohort)

      in_cohort = insert(:account, login: "target_student")
      insert(:cohort_membership, account_id: in_cohort.id, cohort_id: cohort.id)

      wrong_cohort = insert(:account, login: "target_elsewhere")
      insert(:cohort_membership, account_id: wrong_cohort.id, cohort_id: other_cohort.id)

      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      html =
        lv
        |> form("form[phx-change='update_filters']", %{
          "search" => "target",
          "cohort_id" => cohort.id
        })
        |> render_change()

      assert html =~ "target_student"
      refute html =~ "target_elsewhere"
    end

    test "hides the cohort filter for an admin without cohorts.read", %{conn: conn} do
      role = insert(:role, permissions: ["users.read"])
      limited_admin = insert(:account, role: role)
      conn = init_test_session(conn, %{"account_id" => limited_admin.id})

      insert(:cohort, name: "Should Not Appear")

      {:ok, _lv, html} = live(conn, ~p"/admin/users")

      refute html =~ "Should Not Appear"
      refute html =~ "All Cohorts"
    end
  end

  describe "Users page (Pagination & Sorting)" do
    test "changes page size and updates URL", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      lv
      |> form("form[phx-change='update_page_size']", %{"page_size" => "50"})
      |> render_change()

      assert_patched(
        lv,
        ~p"/admin/users?order_by[]=inserted_at&order_directions[]=desc&page=1&page_size=50"
      )
    end

    test "sorts by login when column header is clicked", %{conn: conn} do
      insert(:account, login: "zulu")
      insert(:account, login: "alpha")

      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      lv
      |> element("a", "Login")
      |> render_click()

      assert_patched(
        lv,
        ~p"/admin/users?order_by[]=login&order_directions[]=asc&page=1&page_size=10"
      )
    end

    test "clears cache when clear cache button is clicked", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      html =
        lv
        |> element("button[phx-click='clear_cache']")
        |> render_click()

      assert html =~ "Account cache cleared successfully"
    end
  end

  describe "Users page (Create/Edit actions)" do
    test "opens the create user slide-over via URL and preserves params", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/admin/users/new?page_size=20&search=test")

      assert html =~ "Account Access"
      assert html =~ "Personal Information"
    end

    test "opens the edit user slide-over via URL and preserves params", %{conn: conn} do
      account = insert(:account, login: "target_user")

      {:ok, _lv, html} = live(conn, ~p"/admin/users/#{account.id}/edit?page_size=50")

      assert html =~ "Edit User"
      assert html =~ "target_user"
    end
  end

  describe "Users page (Delete action)" do
    test "shows confirmation modal on delete click", %{conn: conn} do
      account = insert(:account, login: "scammer_boy")

      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      html =
        lv
        |> element("button[phx-click='delete_click'][phx-value-id='#{account.id}']")
        |> render_click()

      assert html =~
               "Are you sure you want to delete this account? This will also block profile access."
    end

    test "deletes the user when confirmed", %{conn: conn} do
      account = insert(:account, login: "doomed_user")

      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      lv
      |> element("button[phx-click='delete_click'][phx-value-id='#{account.id}']")
      |> render_click()

      html = render_click(lv, "confirm_delete")

      assert html =~ "Account deleted successfully"
      refute html =~ "doomed_user"
    end
  end

  describe "Permissions & ACL" do
    setup %{conn: conn} do
      role = insert(:role, permissions: ["users.read"])
      limited_user = insert(:account, role: role)
      conn = init_test_session(conn, %{"account_id" => limited_user.id})

      %{conn: conn, limited_user: limited_user}
    end

    test "user with only read permission cannot see action buttons", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/admin/users")

      assert html =~ "Users"

      refute html =~ "Create User"
      refute html =~ "hero-pencil-square"
      refute html =~ "hero-trash"
    end

    test "user without create permission is redirected from /new", %{conn: conn} do
      {:error, {:live_redirect, %{to: "/admin/users"}}} = live(conn, ~p"/admin/users/new")
    end

    test "user without update permission is redirected from /edit", %{conn: conn} do
      target = insert(:account)

      {:error, {:live_redirect, %{to: "/admin/users"}}} =
        live(conn, ~p"/admin/users/#{target.id}/edit")
    end

    test "user without delete permission cannot trigger delete_click", %{conn: conn} do
      target = insert(:account)
      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      html = render_click(lv, "delete_click", %{"id" => target.id})

      assert html =~ "You don&#39;t have permission to delete users."
    end
  end

  describe "Non-admin role with users CRUD but no roles.read (regression)" do
    setup %{conn: conn} do
      role =
        insert(:role,
          permissions: ["users.read", "users.create", "users.update", "users.delete"]
        )

      limited_user = insert(:account, role: role)
      conn = init_test_session(conn, %{"account_id" => limited_user.id})

      %{conn: conn, limited_user: limited_user}
    end

    test "opens the create user slide-over without crashing and shows role options", %{
      conn: conn
    } do
      assigned_role = insert(:role, name: "assigned_role")

      {:ok, _lv, html} = live(conn, ~p"/admin/users/new")

      assert html =~ "Account Access"
      assert html =~ assigned_role.name
    end

    test "opens the edit user slide-over without crashing and shows role options", %{
      conn: conn
    } do
      assigned_role = insert(:role, name: "assigned_role")
      target = insert(:account)

      {:ok, _lv, html} = live(conn, ~p"/admin/users/#{target.id}/edit")

      assert html =~ "Edit User"
      assert html =~ assigned_role.name
    end
  end

  describe "deleting a user's activity data" do
    test "schedules a purge of the user's raw engagement events", %{conn: conn} do
      student = insert(:account, login: "leaving_student")
      {:ok, lv, _html} = live(conn, ~p"/admin/users")

      lv |> element("#purge-engagement-#{student.id}") |> render_click()
      assert has_element?(lv, "#purge-engagement-modal")

      render_click(lv, "confirm_purge_engagement")

      assert [%{scope: :account, scope_id: scope_id}] =
               Athena.Repo.all(Athena.Engagement.Purge)

      assert scope_id == student.id
    end
  end
end
