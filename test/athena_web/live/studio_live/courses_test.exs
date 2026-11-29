defmodule AthenaWeb.StudioLive.CoursesTest do
  use AthenaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  import Athena.Factory

  setup %{conn: conn} do
    role =
      insert(:role,
        permissions: ["courses.read", "courses.create", "courses.update", "courses.delete"]
      )

    admin = insert(:account, role: role)
    conn = init_test_session(conn, %{"account_id" => admin.id})
    %{conn: conn, admin: admin}
  end

  describe "Courses page (Index)" do
    test "should render the courses list", %{conn: conn} do
      course = insert(:course, title: "Mastering Elixir")

      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      assert html =~ "Courses"
      assert html =~ "Create Course"
      assert html =~ course.title
    end

    test "should handle search functionality and maintain params", %{conn: conn} do
      insert(:course, title: "Phoenix LiveView Guide")
      insert(:course, title: "PostgreSQL Basics")

      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      html =
        lv
        |> form("form[phx-change='search']", %{"search" => "Phoenix"})
        |> render_change()

      assert html =~ "Phoenix LiveView Guide"
      refute html =~ "PostgreSQL Basics"

      assert_patched(
        lv,
        ~p"/studio/courses?order_by[]=inserted_at&order_directions[]=desc&page=1&page_size=10&search=Phoenix"
      )
    end

    test "search functionality is case-insensitive", %{conn: conn} do
      insert(:course, title: "Elixir Masterclass")
      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      html =
        lv
        |> form("form[phx-change='search']", %{"search" => "elixir"})
        |> render_change()

      assert html =~ "Elixir Masterclass"
    end

    test "does not render soft-deleted courses in the list", %{conn: conn} do
      insert(:course, title: "Active Course")
      insert(:course, title: "Deleted Course", deleted_at: DateTime.utc_now())

      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      assert html =~ "Active Course"
      refute html =~ "Deleted Course"
    end

    test "displays the course owner's username in the table", %{conn: conn} do
      course_owner = insert(:account, login: "heisenberg")

      insert(:course, title: "Chemistry 101", owner_id: course_owner.id)

      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      assert html =~ "Chemistry 101"
      assert html =~ "heisenberg"
    end
  end

  describe "Courses page (Pagination & Sorting)" do
    test "changes page size and updates URL", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      lv
      |> form("form[phx-change='update_page_size']", %{"page_size" => "50"})
      |> render_change()

      assert_patched(
        lv,
        ~p"/studio/courses?order_by[]=inserted_at&order_directions[]=desc&page=1&page_size=50"
      )
    end

    test "sorts by title when column header is clicked", %{conn: conn} do
      insert(:course, title: "Zulu Course")
      insert(:course, title: "Alpha Course")

      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      lv
      |> element("a", "Title")
      |> render_click()

      assert_patched(
        lv,
        ~p"/studio/courses?order_by[]=title&order_directions[]=asc&page=1&page_size=10"
      )
    end
  end

  describe "Courses page (Create/Edit actions)" do
    test "should open the create course slide-over via URL and preserve params", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/studio/courses/new?page_size=50&search=test")

      assert html =~ "Course Settings"
      assert html =~ "Visibility Status"
    end

    test "should open the edit course slide-over via URL and preserve params", %{conn: conn} do
      course = insert(:course, title: "Target Course")

      {:ok, _lv, html} = live(conn, ~p"/studio/courses/#{course.id}/edit?page_size=50")

      assert html =~ "Edit Course"
      assert html =~ "Target Course"
    end
  end

  describe "Courses page (Delete action)" do
    test "should show confirmation modal on delete click", %{conn: conn} do
      course = insert(:course, title: "Doomed Course")

      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      html =
        lv
        |> element("button[phx-click='delete_click'][phx-value-id='#{course.id}']")
        |> render_click()

      assert html =~ "Are you sure you want to move this course to the archive?"
    end

    test "should delete the course when confirmed", %{conn: conn} do
      course = insert(:course, title: "Doomed Course")

      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      lv
      |> element("button[phx-click='delete_click'][phx-value-id='#{course.id}']")
      |> render_click()

      html = render_click(lv, "confirm_delete")

      assert html =~ "Course deleted successfully"
      refute html =~ "Doomed Course"
    end
  end

  describe "Permissions & ACL" do
    setup %{conn: conn} do
      role = insert(:role, permissions: ["courses.read"])
      limited_user = insert(:account, role: role)
      conn = init_test_session(conn, %{"account_id" => limited_user.id})

      %{conn: conn, limited_user: limited_user}
    end

    test "should not see action buttons if user only has read permission", %{conn: conn} do
      insert(:course)
      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      assert html =~ "Courses"

      refute html =~ "Create Course"
      refute html =~ "hero-pencil-square"
      refute html =~ "hero-trash"
      refute html =~ "hero-wrench-screwdriver"
    end

    test "should redirect from /new if user lacks create permission", %{conn: conn} do
      {:error, {:live_redirect, %{to: "/studio/courses"}}} = live(conn, ~p"/studio/courses/new")
    end

    test "should redirect from /edit if user lacks update permission", %{conn: conn} do
      target = insert(:course)

      {:error, {:live_redirect, %{to: "/studio/courses"}}} =
        live(conn, ~p"/studio/courses/#{target.id}/edit")
    end

    test "should show error flash on delete_click if user lacks delete permission", %{conn: conn} do
      target = insert(:course)
      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      html = render_click(lv, "delete_click", %{"id" => target.id})

      assert html =~ "Only the owner can delete this course."
    end

    test "should redirect from /edit if user has own_only policy and tries to edit another user's course",
         %{conn: conn} do
      role =
        insert(:role,
          permissions: ["courses.read", "courses.update"],
          policies: %{
            "courses.read" => ["own_only"],
            "courses.update" => ["own_only"]
          }
        )

      instructor = insert(:account, role: role)
      instructor_conn = init_test_session(conn, %{"account_id" => instructor.id})

      other_user = insert(:account)
      target_course = insert(:course, owner_id: other_user.id)

      {:error, {:live_redirect, %{to: "/studio/courses"}}} =
        live(instructor_conn, ~p"/studio/courses/#{target_course.id}/edit")
    end
  end

  describe "Courses page (Badges and Access UI)" do
    setup %{conn: conn} do
      role =
        insert(:role,
          permissions: ["courses.read", "courses.update", "courses.delete"],
          policies: %{"courses.read" => ["own_only"], "courses.update" => ["own_only"]}
        )

      owner = insert(:account, role: role)
      reader = insert(:account, role: role, login: "testreader")
      conn = init_test_session(conn, %{"account_id" => owner.id})

      %{conn: conn, owner: owner, reader: reader}
    end

    test "shows OWNER badge and share count when shared", %{
      conn: conn,
      owner: owner,
      reader: reader
    } do
      course = insert(:course, owner_id: owner.id)

      insert(:course_share, course: course, account_id: reader.id, role: :reader)

      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      assert html =~ "owner"
      assert html =~ "hero-users"
      assert html =~ "1\n"
    end

    test "shows PUBLIC badge", %{conn: conn, owner: owner} do
      insert(:course, owner_id: owner.id, is_public: true)

      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      assert html =~ "Public"
      assert html =~ "hero-globe-alt"
    end

    test "shows WRITER badge for collaborator", %{conn: conn, owner: owner, reader: writer} do
      course = insert(:course, owner_id: owner.id)
      insert(:course_share, course: course, account_id: writer.id, role: :writer)

      writer_conn = init_test_session(conn, %{"account_id" => writer.id})
      {:ok, _lv, html} = live(writer_conn, ~p"/studio/courses")

      assert html =~ "writer"
      refute html =~ "hero-users"
    end
  end

  describe "Courses page (Duplicate action)" do
    test "shows duplicate modal prefilled with a default title on click", %{
      conn: conn,
      admin: admin
    } do
      course = insert(:course, title: "Databases", owner_id: admin.id)

      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      html =
        lv
        |> element("button[phx-click='duplicate_click'][phx-value-id='#{course.id}']")
        |> render_click()

      assert html =~ "Duplicate Course: Databases"
      assert html =~ "Databases (Copy)"
    end

    test "duplicates a course, inserts the draft row, and shows a copying badge", %{
      conn: conn,
      admin: admin
    } do
      course = insert(:course, title: "Databases", code: "DB-1", owner_id: admin.id)

      insert(:course, type: :competition, code: "DB-2")

      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      lv
      |> element("button[phx-click='duplicate_click'][phx-value-id='#{course.id}']")
      |> render_click()

      duplicate_form =
        form(lv, "#duplicate-course-form", %{
          "course_copy" => %{"title" => "Databases v2", "code" => "DB-1"}
        })

      render_change(duplicate_form)
      assert has_element?(lv, "#course_copy_code.input-error")

      render_submit(duplicate_form)
      assert has_element?(lv, "#course_copy_code.input-error")

      html =
        lv
        |> form("#duplicate-course-form", %{
          "course_copy" => %{"title" => "Databases v2", "code" => "DB-2"}
        })
        |> render_submit()

      assert Athena.Repo.get_by!(Athena.Content.Course, source_course_id: course.id).code ==
               "DB-2"

      assert html =~ "Duplicating course in the background"
      assert html =~ "Databases v2"
      assert html =~ "Copying"
    end

    test "shows a validation error for a too-short title", %{conn: conn, admin: admin} do
      course = insert(:course, owner_id: admin.id)

      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      lv
      |> element("button[phx-click='duplicate_click'][phx-value-id='#{course.id}']")
      |> render_click()

      html =
        lv
        |> form("#duplicate-course-form", %{"course_copy" => %{"title" => "ab"}})
        |> render_submit()

      assert html =~ "should be at least 3 character(s)"
    end

    test "shows a retry button once a copy has failed", %{conn: conn, admin: admin} do
      source = insert(:course, owner_id: admin.id)

      insert(:course,
        owner_id: admin.id,
        title: "Failed Copy",
        source_course_id: source.id,
        copy_status: :failed
      )

      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      assert html =~ "Copy failed"
      assert html =~ "retry_duplicate_click"
    end

    test "does not offer Open Builder while a course is still copying", %{
      conn: conn,
      admin: admin
    } do
      source = insert(:course, owner_id: admin.id)

      copying =
        insert(:course,
          owner_id: admin.id,
          title: "Still Copying",
          source_course_id: source.id,
          copy_status: :copying
        )

      {:ok, _lv, html} = live(conn, ~p"/studio/courses")

      refute html =~ ~s(href="/studio/courses/#{copying.id}/builder")
      assert html =~ "Copying in progress"
    end
  end

  describe "Course Share Component" do
    setup %{conn: conn} do
      role =
        insert(:role,
          permissions: ["courses.read", "courses.update", "users.read"],
          policies: %{"courses.read" => ["own_only"], "courses.update" => ["own_only"]}
        )

      owner = insert(:account, role: role)
      target_user = insert(:account, login: "collaborator")
      course = insert(:course, owner_id: owner.id)

      conn = init_test_session(conn, %{"account_id" => owner.id})

      %{conn: conn, owner: owner, course: course, target_user: target_user}
    end

    test "opens share modal and toggles public access", %{conn: conn, course: course} do
      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      html =
        lv
        |> element("button[phx-click='share_click'][phx-value-id='#{course.id}']")
        |> render_click()

      assert html =~ "Share Course:"
      assert html =~ "Public Access"

      html =
        lv
        |> element("#share-#{course.id} form[phx-change='toggle_public']")
        |> render_change(%{"is_public" => "true"})

      assert html =~ "Public"
    end

    test "searches users and adds a share", %{
      conn: conn,
      course: course,
      target_user: target_user
    } do
      {:ok, lv, _html} = live(conn, ~p"/studio/courses")

      lv
      |> element("button[phx-click='share_click'][phx-value-id='#{course.id}']")
      |> render_click()

      html =
        lv
        |> element("#share-#{course.id} form[phx-change='search_users']")
        |> render_change(%{"query" => "collab"})

      assert html =~ target_user.login

      html =
        lv
        |> element(
          "button[phx-click='add_share'][phx-value-account_id='#{target_user.id}'][phx-value-role='reader']"
        )
        |> render_click()

      assert html =~ "select-sm"
      assert html =~ "hero-x-mark"
    end
  end
end
