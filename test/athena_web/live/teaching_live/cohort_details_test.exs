defmodule AthenaWeb.TeachingLive.CohortDetailsTest do
  use AthenaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  import Athena.Factory
  alias Athena.Learning

  setup %{conn: conn} do
    role =
      insert(:role,
        permissions: [
          "cohorts.read",
          "cohorts.update",
          "courses.read",
          "courses.update"
        ]
      )

    admin = insert(:account, role: role)
    conn = init_test_session(conn, %{"account_id" => admin.id})
    %{conn: conn, admin: admin}
  end

  describe "CohortDetails page (Index)" do
    test "should render cohort details, memberships, enrollments and access button", %{
      conn: conn,
      admin: admin
    } do
      cohort = insert(:cohort, name: "Spring Bootcamp", owner_id: admin.id)

      student = insert(:account, login: "test_student")
      {:ok, _membership} = Learning.add_student_to_cohort(admin, cohort.id, student.id)

      course = insert(:course, title: "React Native", owner_id: admin.id)
      {:ok, _enrollment} = Learning.enroll_cohort(admin, cohort.id, course.id)

      {:ok, _lv, html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      assert html =~ "Spring Bootcamp"
      assert html =~ "test_student"
      assert html =~ "React Native"

      assert html =~ "Access"
      assert html =~ "/teaching/cohorts/#{cohort.id}/access/#{course.id}"

      refute html =~ "/teaching/cohorts/#{cohort.id}/engagement/#{course.id}"
    end

    test "shows the Engagement link once the teacher has engagement.read", %{conn: conn} do
      role =
        insert(:role,
          permissions: [
            "cohorts.read",
            "cohorts.update",
            "courses.read",
            "courses.update",
            "engagement.read"
          ]
        )

      teacher = insert(:account, role: role)
      conn = init_test_session(conn, %{"account_id" => teacher.id})

      cohort = insert(:cohort, owner_id: teacher.id)
      course = insert(:course, title: "React Native", owner_id: teacher.id)
      {:ok, _enrollment} = Learning.enroll_cohort(teacher, cohort.id, course.id)

      {:ok, _lv, html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      assert html =~ "Engagement"
      assert html =~ "/teaching/cohorts/#{cohort.id}/engagement/#{course.id}"
    end
  end

  describe "CohortDetails page (Pagination & Sorting for Students)" do
    test "changes page size and updates URL", %{conn: conn, admin: admin} do
      cohort = insert(:cohort, owner_id: admin.id)
      {:ok, lv, _html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      lv
      |> form("form[phx-change='update_page_size']", %{"page_size" => "50"})
      |> render_change()

      assert_patched(
        lv,
        ~p"/teaching/cohorts/#{cohort.id}?order_by[]=inserted_at&order_directions[]=desc&page=1&page_size=50"
      )
    end

    test "sorts by inserted_at when column header is clicked", %{conn: conn, admin: admin} do
      cohort = insert(:cohort, owner_id: admin.id)
      {:ok, lv, _html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      lv
      |> element("a", "Joined At")
      |> render_click()

      assert_patched(
        lv,
        ~p"/teaching/cohorts/#{cohort.id}?order_by[]=inserted_at&order_directions[]=asc&page=1&page_size=20"
      )
    end
  end

  for {page, group_type, course_type, label} <-
        [
          {"cohorts", :academic, :standard, "Course Title"},
          {"teams", :team, :competition, "Competition"}
        ] do
    @tag page: page, group_type: group_type, course_type: course_type, course_label: label
    test "#{page} sorts both tables independently and links member profiles", ctx do
      owner = insert(:account, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(ctx.conn, %{"account_id" => owner.id})
      group = insert(:cohort, owner_id: owner.id, type: ctx.group_type)

      mary = insert(:account, login: "z_mary")
      nick = insert(:account, login: "a_nick")
      insert(:profile, owner: mary, first_name: "Mary", last_name: "Adams", patronymic: "Jane")
      insert(:profile, owner: nick, first_name: "Nick", last_name: "Zane")
      first_member = insert(:cohort_membership, cohort_id: group.id, account_id: mary.id)
      second_member = insert(:cohort_membership, cohort_id: group.id, account_id: nick.id)

      alpha = insert(:course, owner_id: owner.id, type: ctx.course_type, title: "Alpha")
      zulu = insert(:course, owner_id: owner.id, type: ctx.course_type, title: "Zulu")
      first_course = insert(:enrollment, cohort_id: group.id, course_id: alpha.id)
      second_course = insert(:enrollment, cohort_id: group.id, course_id: zulu.id)

      path = "/teaching/#{ctx.page}/#{group.id}"
      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "#memberships a[href='/profile/#{mary.id}']", mary.login)
      assert has_element?(lv, "#memberships td", "Adams Mary Jane")

      lv |> element("thead a", "Full Name") |> render_click()
      assert URI.decode(assert_patch(lv)) =~ "order_by[]=full_name"

      assert row_ids(lv, "memberships") ==
               ["memberships-#{first_member.id}", "memberships-#{second_member.id}"]

      lv |> element("thead a", ctx.course_label) |> render_click()
      url = assert_patch(lv)
      query = url |> URI.parse() |> Map.fetch!(:query) |> Plug.Conn.Query.decode()
      assert %{"order_by" => ["full_name"], "courses" => %{"order_by" => ["title"]}} = query

      assert row_ids(lv, "enrollments") ==
               ["enrollments-#{first_course.id}", "enrollments-#{second_course.id}"]

      {:ok, lv, _html} = live(conn, url)
      lv |> element("thead a", "Login") |> render_click()

      query =
        lv |> assert_patch() |> URI.parse() |> Map.fetch!(:query) |> Plug.Conn.Query.decode()

      assert %{"order_by" => ["login"], "courses" => %{"order_by" => ["title"]}} = query

      assert row_ids(lv, "memberships") ==
               ["memberships-#{second_member.id}", "memberships-#{first_member.id}"]
    end
  end

  defp row_ids(view, table_id) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("##{table_id} > tr")
    |> LazyHTML.attributes()
    |> Enum.map(&List.keyfind!(&1, "id", 0))
    |> Enum.map(&elem(&1, 1))
  end

  describe "CohortDetails page (Add Actions)" do
    test "should open the add student slide-over via URL and preserve params", %{
      conn: conn,
      admin: admin
    } do
      cohort = insert(:cohort, owner_id: admin.id)
      {:ok, _lv, html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}/add_student?page_size=50")

      assert html =~ "Add Student to Cohort"
      assert html =~ "Search Student"
    end

    test "should open the assign course slide-over via URL and preserve params", %{
      conn: conn,
      admin: admin
    } do
      cohort = insert(:cohort, owner_id: admin.id)
      {:ok, _lv, html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}/enroll_course?page_size=50")

      assert html =~ "Assign Course to Cohort"
      assert html =~ "Search Course by Title"
    end
  end

  describe "CohortDetails page (Remove Actions)" do
    test "should delete a membership when confirmed", %{conn: conn, admin: admin} do
      cohort = insert(:cohort, owner_id: admin.id)
      student = insert(:account, login: "doomed_student")
      {:ok, membership} = Learning.add_student_to_cohort(admin, cohort.id, student.id)

      {:ok, lv, _html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      lv
      |> element("button[phx-click='delete_click'][phx-value-id='#{membership.id}']")
      |> render_click()

      html = render_click(lv, "confirm_delete")

      assert html =~ "Student removed from cohort"
      refute html =~ "doomed_student"
    end

    test "should delete an enrollment when confirmed", %{conn: conn, admin: admin} do
      cohort = insert(:cohort, owner_id: admin.id)
      course = insert(:course, title: "Doomed Course", owner_id: admin.id)
      {:ok, enrollment} = Learning.enroll_cohort(admin, cohort.id, course.id)

      {:ok, lv, _html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      lv
      |> element("button[phx-click='delete_enrollment_click'][phx-value-id='#{enrollment.id}']")
      |> render_click()

      html = render_click(lv, "confirm_delete_enrollment")

      assert html =~ "Course assignment removed"
      refute html =~ "Doomed Course"
    end
  end

  describe "Permissions & ACL (Missing Permissions)" do
    setup %{conn: conn} do
      role = insert(:role, permissions: ["cohorts.read"])
      limited_user = insert(:account, role: role)
      conn = init_test_session(conn, %{"account_id" => limited_user.id})

      %{conn: conn, limited_user: limited_user}
    end

    test "should not see action buttons if user lacks permissions", %{conn: conn} do
      super_admin = insert(:account, role: insert(:role, permissions: ["admin"]))

      cohort = insert(:cohort)
      student = insert(:account)
      Learning.add_student_to_cohort(super_admin, cohort.id, student.id)

      course = insert(:course)
      Learning.enroll_cohort(super_admin, cohort.id, course.id)

      {:ok, _lv, html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      refute html =~ "hero-user-plus"
      refute html =~ "hero-book-open size-4"
      refute html =~ "phx-click=\"delete_click\""
    end

    test "should show error flash if user tries to trigger delete membership", %{conn: conn} do
      super_admin = insert(:account, role: insert(:role, permissions: ["admin"]))
      cohort = insert(:cohort)
      student = insert(:account)
      {:ok, membership} = Learning.add_student_to_cohort(super_admin, cohort.id, student.id)

      {:ok, lv, _html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      html = render_click(lv, "delete_click", %{"id" => membership.id})

      assert html =~ "Permission denied"
    end
  end

  describe "Permissions & ACL (Policies: own_only)" do
    setup %{conn: conn} do
      role =
        insert(:role,
          permissions: [
            "cohorts.read",
            "cohorts.update",
            "courses.read",
            "courses.update"
          ],
          policies: %{
            "cohorts.read" => ["own_only"],
            "cohorts.update" => ["own_only"],
            "courses.read" => ["own_only"],
            "courses.update" => ["own_only"]
          }
        )

      instructor = insert(:account, role: role)
      inst_profile = insert(:instructor, owner_id: instructor.id)
      conn = init_test_session(conn, %{"account_id" => instructor.id})

      %{conn: conn, instructor: instructor, inst_profile: inst_profile}
    end

    test "shows action buttons ONLY for owned cohorts and enrollments", %{
      conn: conn,
      instructor: instructor
    } do
      my_cohort = insert(:cohort, owner_id: instructor.id)

      student = insert(:account)
      {:ok, my_membership} = Learning.add_student_to_cohort(instructor, my_cohort.id, student.id)

      my_course = insert(:course, owner_id: instructor.id)
      {:ok, my_enrollment} = Learning.enroll_cohort(instructor, my_cohort.id, my_course.id)

      {:ok, _lv, my_html} = live(conn, ~p"/teaching/cohorts/#{my_cohort.id}")

      assert my_html =~ ~p"/teaching/cohorts/#{my_cohort.id}/add_student"
      assert my_html =~ ~s(phx-value-id="#{my_membership.id}")
      assert my_html =~ ~s(phx-value-id="#{my_enrollment.id}")
    end

    test "shows action buttons for cohort if user is co-instructor", %{
      conn: conn,
      inst_profile: inst_profile
    } do
      super_admin = insert(:account, role: insert(:role, permissions: ["admin"]))
      shared_cohort = insert(:cohort, owner_id: super_admin.id)

      Learning.update_cohort(super_admin, shared_cohort, %{
        "instructor_ids" => [inst_profile.id]
      })

      {:ok, _lv, html} = live(conn, ~p"/teaching/cohorts/#{shared_cohort.id}")

      assert html =~ ~p"/teaching/cohorts/#{shared_cohort.id}/add_student"
    end

    test "redirects on mount if trying to access someone else's cohort without rights", %{
      conn: conn
    } do
      other_cohort = insert(:cohort, owner_id: Ecto.UUID.generate())

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, ~p"/teaching/cohorts/#{other_cohort.id}")

      assert to == "/teaching/cohorts"
    end

    test "redirects with error if forcing add_student on someone else's cohort", %{conn: conn} do
      other_cohort = insert(:cohort, owner_id: Ecto.UUID.generate())

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, ~p"/teaching/cohorts/#{other_cohort.id}/add_student")

      assert to == "/teaching/cohorts"
    end
  end

  describe "deleting a group's activity data" do
    test "is offered only to accounts allowed to delete engagement data", %{
      conn: conn,
      admin: admin
    } do
      cohort = insert(:cohort, owner_id: admin.id)
      {:ok, lv, _html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")

      refute has_element?(lv, "#purge-cohort-engagement")
    end

    test "schedules a purge of the group's raw engagement events", %{conn: conn} do
      admin = insert(:account, role: insert(:role, permissions: ["admin"]))
      conn = init_test_session(conn, %{"account_id" => admin.id})
      cohort = insert(:cohort, owner_id: admin.id)

      {:ok, lv, _html} = live(conn, ~p"/teaching/cohorts/#{cohort.id}")
      lv |> element("#purge-cohort-engagement") |> render_click()
      render_click(lv, "confirm_purge_engagement")

      assert [%{scope: :cohort, scope_id: scope_id}] = Athena.Repo.all(Athena.Engagement.Purge)
      assert scope_id == cohort.id
    end
  end
end
