defmodule Athena.Content.CoursesTest do
  use Athena.DataCase, async: true

  alias Athena.Content.Courses
  alias Athena.Content.Course
  alias Athena.Content.Workers.CourseDeepCopy
  import Athena.Factory

  setup do
    admin_role =
      insert(:role,
        permissions: [
          "admin",
          "courses.read",
          "courses.create",
          "courses.update",
          "courses.delete"
        ]
      )

    admin = insert(:account, role: admin_role)

    instructor_role =
      insert(:role,
        permissions: [
          "courses.read",
          "courses.create",
          "courses.update",
          "courses.delete",
          "library.read"
        ],
        policies: %{
          "courses.read" => ["own_only"],
          "library.read" => ["own_only"],
          "courses.update" => ["own_only"],
          "courses.delete" => ["own_only"]
        }
      )

    instructor = insert(:account, role: instructor_role)
    other_instructor = insert(:account, role: instructor_role)

    student = insert(:account, role: insert(:role, permissions: []))

    %{
      admin: admin,
      instructor: instructor,
      other_instructor: other_instructor,
      student: student
    }
  end

  describe "list_courses/2 (With ACL)" do
    test "returns a paginated list of all active courses for admin", %{admin: admin} do
      insert_list(3, :course)

      {:ok, {courses, meta}} = Courses.list_courses(admin, %{"page" => 1, "page_size" => 2})

      assert length(courses) == 2
      assert meta.total_count == 3
    end

    test "excludes soft-deleted courses from the list", %{admin: admin} do
      active_course = insert(:course)
      insert(:course, deleted_at: DateTime.utc_now())

      {:ok, {courses, _meta}} = Courses.list_courses(admin, %{})

      assert length(courses) == 1
      assert hd(courses).id == active_course.id
    end

    test "applies own_only policy and returns only instructor's courses", %{
      instructor: instructor,
      other_instructor: other_instructor
    } do
      my_course = insert(:course, owner_id: instructor.id)
      _other_course = insert(:course, owner_id: other_instructor.id)

      {:ok, {courses, meta}} = Courses.list_courses(instructor, %{})

      assert length(courses) == 1
      assert hd(courses).id == my_course.id
      assert meta.total_count == 1
    end

    test "filters by title (case-insensitive)", %{admin: admin} do
      insert(:course, title: "Advanced Elixir")
      insert(:course, title: "Elixir Basics")
      insert(:course, title: "Ruby on Rails")

      {:ok, {courses, _meta}} = Courses.list_courses(admin, %{"search" => "elixir"})

      assert length(courses) == 2
    end

    test "filters by code (case-insensitive)", %{admin: admin} do
      insert(:course, title: "Math 101", code: "MATH-101")
      insert(:course, title: "Physics 101", code: "PHYS-101")
      insert(:course, title: "Chemistry", code: nil)

      {:ok, {courses, _meta}} = Courses.list_courses(admin, %{"search" => "math"})

      assert length(courses) == 1
      assert hd(courses).code == "MATH-101"
    end

    test "search matches title OR code", %{admin: admin} do
      insert(:course, title: "Advanced Elixir", code: "ELX-ADV")
      insert(:course, title: "Ruby on Rails", code: "ROR-101")
      insert(:course, title: "Python Basics", code: nil)

      # Search by title substring
      {:ok, {courses, _meta}} = Courses.list_courses(admin, %{"search" => "ruby"})
      assert length(courses) == 1

      # Search by code substring
      {:ok, {courses, _meta}} = Courses.list_courses(admin, %{"search" => "elx"})
      assert length(courses) == 1

      # Search matches both title and code courses
      {:ok, {courses, _meta}} = Courses.list_courses(admin, %{"search" => "advanced"})
      assert length(courses) == 1
    end

    test "search excludes soft-deleted courses", %{admin: admin} do
      insert(:course, title: "Active Course", code: "ACT-001")
      insert(:course, title: "Deleted Course", code: "DEL-001", deleted_at: DateTime.utc_now())

      {:ok, {courses, _meta}} = Courses.list_courses(admin, %{"search" => "deleted"})

      assert courses == []
    end
  end

  describe "list_accessible_course_ids/1" do
    test "returns all active course IDs for admin", %{admin: admin} do
      course1 = insert(:course)
      course2 = insert(:course)
      insert(:course, deleted_at: DateTime.utc_now())

      ids = Courses.list_accessible_course_ids(admin)

      assert length(ids) >= 2
      assert course1.id in ids
      assert course2.id in ids
    end

    test "returns only owned course IDs for instructor", %{
      instructor: instructor,
      other_instructor: other_instructor
    } do
      my_course = insert(:course, owner_id: instructor.id)
      _other_course = insert(:course, owner_id: other_instructor.id)

      ids = Courses.list_accessible_course_ids(instructor)

      assert ids == [my_course.id]
    end
  end

  describe "get_course/1 (Without ACL - Internal/Student)" do
    test "returns the course if it exists and is not deleted" do
      course = insert(:course)

      assert {:ok, fetched_course} = Courses.get_course(course.id)
      assert fetched_course.id == course.id
    end

    test "returns error if course is soft-deleted" do
      course = insert(:course, deleted_at: DateTime.utc_now())

      assert {:error, :not_found} = Courses.get_course(course.id)
    end

    test "returns error if course does not exist" do
      assert {:error, :not_found} = Courses.get_course(Ecto.UUID.generate())
    end
  end

  describe "get_course/2 (With ACL - Studio)" do
    test "returns course if user has admin permissions", %{admin: admin} do
      course = insert(:course)
      assert {:ok, fetched_course} = Courses.get_course(admin, course.id)
      assert fetched_course.id == course.id
    end

    test "returns course if instructor owns it", %{instructor: instructor} do
      course = insert(:course, owner_id: instructor.id)
      assert {:ok, fetched_course} = Courses.get_course(instructor, course.id)
      assert fetched_course.id == course.id
    end

    test "returns not_found error if instructor does not own the course", %{
      instructor: instructor,
      other_instructor: other_instructor
    } do
      course = insert(:course, owner_id: other_instructor.id)
      assert {:error, :not_found} = Courses.get_course(instructor, course.id)
    end
  end

  describe "create_course/2" do
    test "creates a course with valid attributes and auto-sets owner", %{admin: admin} do
      attrs = %{"title" => "Elixir for Pro", "description" => "Deep dive"}

      assert {:ok, %Course{} = course} = Courses.create_course(admin, attrs)
      assert course.title == "Elixir for Pro"
      assert course.status == :draft
      assert course.owner_id == admin.id
    end

    test "returns error changeset with invalid attributes", %{admin: admin} do
      assert {:error, changeset} = Courses.create_course(admin, %{"title" => ""})
      assert "can't be blank" in errors_on(changeset).title
    end

    test "returns forbidden if user lacks create permission", %{student: student} do
      assert {:error, :forbidden} =
               Courses.create_course(student, %{"title" => "Hacked Course"})
    end
  end

  describe "update_course/3" do
    test "updates course attributes", %{admin: admin} do
      course = insert(:course, title: "Old Title")

      assert {:ok, updated} = Courses.update_course(admin, course, %{"title" => "New Title"})
      assert updated.title == "New Title"
    end

    test "returns error changeset for invalid update", %{admin: admin} do
      course = insert(:course)

      assert {:error, changeset} = Courses.update_course(admin, course, %{"title" => "ab"})
      assert "should be at least 3 character(s)" in errors_on(changeset).title
    end

    test "instructor can update their own course", %{instructor: instructor} do
      course = insert(:course, owner_id: instructor.id)

      assert {:ok, updated} =
               Courses.update_course(instructor, course, %{"title" => "My Updated Course"})

      assert updated.title == "My Updated Course"
    end

    test "returns forbidden if instructor tries to update someone else's course", %{
      instructor: instructor,
      other_instructor: other
    } do
      course = insert(:course, owner_id: other.id)

      assert {:error, :forbidden} =
               Courses.update_course(instructor, course, %{"title" => "Hacked"})
    end
  end

  describe "soft_delete_course/2" do
    test "sets deleted_at timestamp", %{admin: admin} do
      course = insert(:course)

      assert {:ok, deleted_course} = Courses.soft_delete_course(admin, course)
      assert deleted_course.deleted_at != nil

      assert {:error, :not_found} = Courses.get_course(course.id)
    end

    test "instructor can delete their own course", %{instructor: instructor} do
      course = insert(:course, owner_id: instructor.id)
      assert {:ok, deleted} = Courses.soft_delete_course(instructor, course)
      assert deleted.deleted_at != nil
    end

    test "returns forbidden if instructor tries to delete someone else's course", %{
      instructor: instructor,
      other_instructor: other
    } do
      course = insert(:course, owner_id: other.id)
      assert {:error, :forbidden} = Courses.soft_delete_course(instructor, course)
    end
  end

  describe "get_courses_map/1" do
    test "returns a map of active courses keyed by their IDs" do
      course1 = insert(:course)
      course2 = insert(:course)
      _unrelated_course = insert(:course)

      result = Courses.get_courses_map([course1.id, course2.id])

      assert is_map(result)
      assert map_size(result) == 2
      assert Map.has_key?(result, course1.id)
      assert Map.has_key?(result, course2.id)
      assert result[course1.id].title == course1.title
    end

    test "ignores non-existent IDs" do
      course = insert(:course)
      fake_id = Ecto.UUID.generate()

      result = Courses.get_courses_map([course.id, fake_id])

      assert map_size(result) == 1
      assert Map.has_key?(result, course.id)
      refute Map.has_key?(result, fake_id)
    end

    test "excludes soft-deleted courses" do
      active_course = insert(:course)
      deleted_course = insert(:course, deleted_at: DateTime.utc_now(:second))

      result = Courses.get_courses_map([active_course.id, deleted_course.id])

      assert map_size(result) == 1
      assert Map.has_key?(result, active_course.id)
      refute Map.has_key?(result, deleted_course.id)
    end

    test "returns an empty map for an empty list" do
      assert Courses.get_courses_map([]) == %{}
    end
  end

  describe "search_courses_by_title/3" do
    test "returns courses matching the title query (case-insensitive)", %{admin: admin} do
      course1 = insert(:course, title: "Advanced Elixir")
      course2 = insert(:course, title: "Elixir Basics")
      _course3 = insert(:course, title: "Ruby on Rails")

      results = Courses.search_courses_by_title(admin, "elixir")

      assert length(results) == 2
      ids = Enum.map(results, & &1.id)
      assert course1.id in ids
      assert course2.id in ids
    end

    test "respects the provided limit", %{admin: admin} do
      insert(:course, title: "Test Course 1")
      insert(:course, title: "Test Course 2")
      insert(:course, title: "Test Course 3")
      insert(:course, title: "Test Course 4")

      results = Courses.search_courses_by_title(admin, "Test", limit: 2)

      assert length(results) == 2
    end

    test "excludes soft-deleted courses", %{admin: admin} do
      active_course = insert(:course, title: "Phoenix LiveView")

      _deleted_course =
        insert(:course, title: "Phoenix Fundamentals", deleted_at: DateTime.utc_now(:second))

      results = Courses.search_courses_by_title(admin, "Phoenix")

      assert length(results) == 1
      assert hd(results).id == active_course.id
    end

    test "returns an empty list if no courses match", %{admin: admin} do
      insert(:course, title: "React Basics")

      results = Courses.search_courses_by_title(admin, "Vue")

      assert results == []
    end

    test "respects own_only policy when searching", %{
      instructor: instructor,
      other_instructor: other
    } do
      insert(:course, title: "Elixir by me", owner_id: instructor.id)
      insert(:course, title: "Elixir by other", owner_id: other.id)

      results = Courses.search_courses_by_title(instructor, "Elixir")

      assert length(results) == 1
      assert hd(results).title == "Elixir by me"
    end
  end

  describe "Sharing and Roles Logic" do
    setup %{instructor: owner, other_instructor: collaborator} do
      course = insert(:course, owner_id: owner.id)
      %{course: course, owner: owner, collaborator: collaborator}
    end

    test "share_course creates a share and upserts role", %{
      owner: owner,
      course: course,
      collaborator: collaborator
    } do
      assert {:ok, share} = Courses.share_course(owner, course, collaborator.id, :reader)
      assert share.role == :reader

      assert {:ok, updated_share} = Courses.share_course(owner, course, collaborator.id, :writer)
      assert updated_share.role == :writer

      shares = Courses.list_course_shares(course)
      assert length(shares) == 1
      assert hd(shares).account_id == collaborator.id
      assert hd(shares).role == :writer
    end

    test "update_course respects reader and writer roles", %{
      owner: owner,
      course: course,
      collaborator: collaborator
    } do
      Courses.share_course(owner, course, collaborator.id, :reader)

      assert {:error, :forbidden} =
               Courses.update_course(collaborator, course, %{"title" => "Hacked"})

      Courses.share_course(owner, course, collaborator.id, :writer)

      assert {:ok, updated} =
               Courses.update_course(collaborator, course, %{"title" => "Collab Edit"})

      assert updated.title == "Collab Edit"
    end

    test "revoke_course_share removes access completely", %{
      owner: owner,
      course: course,
      collaborator: collaborator
    } do
      Courses.share_course(owner, course, collaborator.id, :reader)
      assert {:ok, :revoked} = Courses.revoke_course_share(owner, course, collaborator.id)

      assert Courses.list_course_shares(course) == []

      assert {:error, :forbidden} =
               Courses.update_course(collaborator, course, %{"title" => "Hacked"})
    end

    test "toggle_course_public changes visibility", %{owner: owner, course: course} do
      assert {:ok, updated} = Courses.toggle_course_public(owner, course, true)
      assert updated.is_public == true
    end

    test "list_courses scope includes shared and public courses for non-owners", %{
      owner: owner,
      course: course,
      collaborator: collaborator
    } do
      public_course = insert(:course, owner_id: owner.id, is_public: true)

      Courses.share_course(owner, course, collaborator.id, :reader)

      {:ok, {fetched_courses, _}} = Courses.list_courses(collaborator, %{})
      ids = Enum.map(fetched_courses, & &1.id)

      assert course.id in ids
      assert public_course.id in ids
    end

    test "share_course returns error when trying to share with owner (prevent self-sharing)", %{
      owner: owner,
      course: course
    } do
      assert {:error, :cannot_share_with_owner} =
               Courses.share_course(owner, course, owner.id, :reader)
    end

    test "writer via CourseShare CANNOT share, revoke or toggle public visibility", %{
      owner: owner,
      course: course,
      collaborator: collaborator
    } do
      Courses.share_course(owner, course, collaborator.id, :writer)
      third_guy = insert(:account)

      assert {:error, :forbidden} =
               Courses.share_course(collaborator, course, third_guy.id, :reader)

      assert {:error, :forbidden} = Courses.revoke_course_share(collaborator, course, owner.id)
      assert {:error, :forbidden} = Courses.toggle_course_public(collaborator, course, true)
    end

    test "list_courses excludes soft-deleted courses even if they were shared", %{
      owner: owner,
      collaborator: collaborator
    } do
      course = insert(:course, owner_id: owner.id)
      Courses.share_course(owner, course, collaborator.id, :reader)
      Courses.soft_delete_course(owner, course)
      {:ok, {fetched_courses, _}} = Courses.list_courses(collaborator, %{})
      ids = Enum.map(fetched_courses, & &1.id)

      refute course.id in ids
    end
  end

  describe "Course Workspace (Library Blocks)" do
    setup %{instructor: owner, other_instructor: hacker} do
      course = insert(:course, owner_id: owner.id)
      library_block = insert(:library_block, owner_id: owner.id)

      %{course: course, library_block: library_block, owner: owner, hacker: hacker}
    end

    test "pin_library_block/3 successfully pins a block to a course", %{
      owner: owner,
      course: course,
      library_block: library_block
    } do
      assert {:ok, _course_lib_block} =
               Courses.pin_library_block(owner, course.id, library_block.id)

      pinned = Courses.list_course_workspace_blocks(owner, course.id)
      assert length(pinned) == 1
      assert hd(pinned).id == library_block.id
    end

    test "pin_library_block/3 prevents pinning the same block twice", %{
      owner: owner,
      course: course,
      library_block: library_block
    } do
      assert {:ok, _} = Courses.pin_library_block(owner, course.id, library_block.id)

      assert {:error, %Ecto.Changeset{}} =
               Courses.pin_library_block(owner, course.id, library_block.id)
    end

    test "pin_library_block/3 returns forbidden if user lacks write access to course", %{
      hacker: hacker,
      course: course,
      library_block: library_block
    } do
      assert {:error, :forbidden} =
               Courses.pin_library_block(hacker, course.id, library_block.id)
    end

    test "unpin_library_block/3 successfully removes a block from a course", %{
      owner: owner,
      course: course,
      library_block: library_block
    } do
      Courses.pin_library_block(owner, course.id, library_block.id)

      assert {:ok, {1, nil}} = Courses.unpin_library_block(owner, course.id, library_block.id)
      assert Courses.list_course_workspace_blocks(owner, course.id) == []
    end

    test "unpin_library_block/3 returns forbidden if user lacks write access", %{
      owner: owner,
      hacker: hacker,
      course: course,
      library_block: library_block
    } do
      Courses.pin_library_block(owner, course.id, library_block.id)

      assert {:error, :forbidden} =
               Courses.unpin_library_block(hacker, course.id, library_block.id)
    end

    test "list_course_workspace_blocks/2 returns only blocks pinned to the specific course", %{
      owner: owner,
      course: course
    } do
      lb1 = insert(:library_block, owner_id: owner.id)
      lb2 = insert(:library_block, owner_id: owner.id)
      lb3 = insert(:library_block, owner_id: owner.id)

      Courses.pin_library_block(owner, course.id, lb1.id)
      Courses.pin_library_block(owner, course.id, lb3.id)

      blocks = Courses.list_course_workspace_blocks(owner, course.id)

      assert length(blocks) == 2

      ids = Enum.map(blocks, & &1.id)
      assert lb1.id in ids
      assert lb3.id in ids
      refute lb2.id in ids
    end

    test "list_course_workspace_blocks/2 returns error if user cannot read the course", %{
      hacker: hacker,
      course: course
    } do
      assert {:error, :not_found} = Courses.list_course_workspace_blocks(hacker, course.id)
    end
  end

  describe "duplicate_course/3" do
    test "creates a draft copy and enqueues a CourseDeepCopy job", %{admin: admin} do
      source = insert(:course, title: "Databases", description: "Original desc", type: :standard)

      assert {:ok, %Course{} = copy} = Courses.duplicate_course(admin, source.id, "Databases v2")

      assert copy.id != source.id
      assert copy.title == "Databases v2"
      assert copy.description == "Original desc"
      assert copy.type == :standard
      assert copy.status == :draft
      assert copy.owner_id == admin.id
      assert copy.source_course_id == source.id
      assert copy.copy_status == :copying
      assert is_nil(copy.code)

      assert_enqueued(
        worker: CourseDeepCopy,
        args: %{new_course_id: copy.id, source_course_id: source.id}
      )
    end

    test "instructor can duplicate their own course", %{instructor: instructor} do
      source = insert(:course, owner_id: instructor.id)

      assert {:ok, copy} = Courses.duplicate_course(instructor, source.id, "My Copy")
      assert copy.owner_id == instructor.id
    end

    test "returns forbidden if instructor does not own or edit the course", %{
      instructor: instructor,
      other_instructor: other
    } do
      source = insert(:course, owner_id: other.id)

      assert {:error, :forbidden} = Courses.duplicate_course(instructor, source.id, "Stolen")
    end

    test "returns not_found for a non-existent source course", %{admin: admin} do
      assert {:error, :not_found} =
               Courses.duplicate_course(admin, Ecto.UUID.generate(), "Ghost")
    end

    test "returns a changeset error for an invalid new title", %{admin: admin} do
      source = insert(:course)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Courses.duplicate_course(admin, source.id, "ab")

      assert "should be at least 3 character(s)" in errors_on(changeset).title
    end

    test "does not affect cohorts enrolled in the source course", %{admin: admin} do
      source = insert(:course)
      cohort = insert(:cohort)
      insert(:enrollment, course_id: source.id, cohort_id: cohort.id, account_id: nil)

      assert {:ok, copy} = Courses.duplicate_course(admin, source.id, "New Version")

      assert copy.id != source.id
      assert {:ok, reloaded_source} = Courses.get_course(source.id)
      assert reloaded_source.title == source.title
    end
  end

  describe "Course Code Field" do
    test "creates a course with a valid code", %{admin: admin} do
      attrs = %{"title" => "Database Systems", "code" => "DB-2026"}

      assert {:ok, %Course{} = course} = Courses.create_course(admin, attrs)
      assert course.code == "DB-2026"
    end

    test "creates a course without a code (nil by default)", %{admin: admin} do
      attrs = %{"title" => "Mathematics"}

      assert {:ok, %Course{} = course} = Courses.create_course(admin, attrs)
      assert is_nil(course.code)
    end

    test "empty code string is converted to nil", %{admin: admin} do
      attrs = %{"title" => "Physics", "code" => ""}

      assert {:ok, %Course{} = course} = Courses.create_course(admin, attrs)
      assert is_nil(course.code)
    end

    test "validates code format - allows alphanumeric, hyphens, underscores, dots, slashes, plus",
         %{
           admin: admin
         } do
      valid_codes = ["DB-2026", "MA-09.05.01-2025", "CS_W2026", "DB+Advanced", "AI/ML"]

      Enum.each(valid_codes, fn code ->
        attrs = %{"title" => "Test Course #{code}", "code" => code}
        assert {:ok, course} = Courses.create_course(admin, attrs)
        assert course.code == code

        # Clean up
        Courses.soft_delete_course(admin, course)
      end)
    end

    test "rejects code with invalid characters", %{admin: admin} do
      invalid_codes = ["DB 2026", "DB@2026", "DB&2026"]

      Enum.each(invalid_codes, fn code ->
        attrs = %{"title" => "Test Course #{code}", "code" => code}
        assert {:error, changeset} = Courses.create_course(admin, attrs)

        assert errors_on(changeset).code == [
                 "must contain only letters, digits, hyphens, underscores, dots, slashes, or plus signs (max 50 characters)"
               ]
      end)
    end

    test "rejects code longer than 50 characters", %{admin: admin} do
      long_code = String.duplicate("A", 51)
      attrs = %{"title" => "Long Code Course", "code" => long_code}

      assert {:error, changeset} = Courses.create_course(admin, attrs)

      assert errors_on(changeset).code == [
               "must contain only letters, digits, hyphens, underscores, dots, slashes, or plus signs (max 50 characters)"
             ]
    end

    test "enforces unique code constraint", %{admin: admin} do
      attrs = %{"title" => "First Course", "code" => "UNIQUE-001"}

      assert {:ok, _course1} = Courses.create_course(admin, attrs)

      assert {:error, changeset} =
               Courses.create_course(admin, %{"title" => "Second Course", "code" => "UNIQUE-001"})

      assert "has already been taken" in errors_on(changeset).code
    end

    test "allows duplicate nil codes", %{admin: admin} do
      attrs1 = %{"title" => "Course Without Code 1"}
      attrs2 = %{"title" => "Course Without Code 2"}

      assert {:ok, _course1} = Courses.create_course(admin, attrs1)
      assert {:ok, _course2} = Courses.create_course(admin, attrs2)
    end

    test "updates course code", %{admin: admin} do
      course = insert(:course, title: "Original Title")

      assert {:ok, updated} = Courses.update_course(admin, course, %{"code" => "UPDATED-2026"})
      assert updated.code == "UPDATED-2026"
    end

    test "clears course code when set to empty", %{admin: admin} do
      course = insert(:course, title: "Original Title", code: "OLD-CODE")

      assert {:ok, updated} = Courses.update_course(admin, course, %{"code" => ""})
      assert is_nil(updated.code)
    end
  end
end
