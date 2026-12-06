defmodule Athena.Learning.Cohorts do
  @moduledoc """
  Internal business logic for Cohort management.

  Handles CRUD operations for `Cohort` and manages the many-to-many
  relationships with `Instructor` and the one-to-many relationships
  with `CohortMembership` (students).
  """

  import Ecto.Query
  alias Athena.Repo
  require Logger

  alias Athena.Learning.{
    Cohort,
    Instructor,
    CohortMembership,
    CohortInstructor,
    Instructors,
    Enrollment
  }

  alias Athena.{Identity, Content, Messaging}
  alias Athena.Audit

  @doc """
  Retrieves a paginated list of cohorts, scoped by user permissions.

  ## Options

    * `:instructor_id` - only cohorts this instructor is assigned to. A
      `many_to_many` cannot be expressed as a Flop filter, so it is joined in
      here, before `Flop.validate_and_run/3`, which keeps the page counts
      consistent with the filter.
    * `:course_id` - only cohorts with an enrollment in the selected course.
  """
  @spec list_cohorts(map(), map(), keyword()) ::
          {:ok, {[Cohort.t()], Flop.Meta.t()}} | {:error, Flop.Meta.t()}
  def list_cohorts(user, params \\ %{}, opts \\ []) do
    base_query =
      from(c in Cohort)
      |> scope_cohort_reads(user)
      |> filter_by_instructor(Keyword.get(opts, :instructor_id))
      |> filter_by_course(Keyword.get(opts, :course_id))

    case Flop.validate_and_run(base_query, params, for: Cohort) do
      {:ok, {cohorts, meta}} ->
        cohorts = Repo.preload(cohorts, :instructors)
        {:ok, {enrich_cohorts(cohorts), meta}}

      error ->
        error
    end
  end

  defp filter_by_instructor(query, nil), do: query
  defp filter_by_instructor(query, ""), do: query

  defp filter_by_instructor(query, instructor_id) do
    from c in query,
      join: ci in CohortInstructor,
      on: ci.cohort_id == c.id,
      where: ci.instructor_id == ^instructor_id
  end

  defp filter_by_course(query, nil), do: query

  defp filter_by_course(query, course_id) do
    enrolled_cohorts =
      from e in Enrollment,
        where: e.course_id == ^course_id and not is_nil(e.cohort_id),
        select: e.cohort_id

    where(query, [c], c.id in subquery(enrolled_cohorts))
  end

  @doc """
  Retrieves a single cohort safely.
  """
  def get_cohort(user, id) do
    Cohort
    |> where([c], c.id == ^id)
    |> scope_cohort_reads(user)
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      cohort -> {:ok, enrich_cohorts(Repo.preload(cohort, :instructors))}
    end
  end

  @doc """
  The cohorts enrolled in a course - for the cross-cohort comparison
  screen's cohort picker. A cohort-level enrollment is one `Enrollment` row
  with both `course_id` and `cohort_id` set (as opposed to an individual
  student enrollment, which has `cohort_id: nil`), so this is exactly the
  set of cohorts an enrollment join into `course_id` produces, filtered
  through the same `scope_cohort_reads/2` ACL `list_cohorts/2`/`get_cohort/2`
  already apply - a teacher only sees cohorts they're otherwise allowed to
  read.
  """
  @spec list_cohorts_for_course(map(), binary()) :: [Cohort.t()]
  def list_cohorts_for_course(user, course_id) do
    cohort_ids_query =
      from e in Enrollment,
        where: e.course_id == ^course_id and not is_nil(e.cohort_id),
        select: e.cohort_id,
        distinct: true

    Cohort
    |> where([c], c.id in subquery(cohort_ids_query))
    |> order_by([c], asc: c.name)
    |> scope_cohort_reads(user)
    |> Repo.all()
    |> Repo.preload(:instructors)
    |> enrich_cohorts()
  end

  @doc """
  Creates a new cohort.

  Optionally accepts a list of instructor IDs in `instructor_ids` to assign them immediately.
  """
  @spec create_cohort(map(), map()) ::
          {:ok, Cohort.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def create_cohort(user, attrs) do
    if Identity.can?(user, "cohorts.create") do
      user
      |> do_create_cohort(attrs)
      |> Audit.on_ok(
        "cohort.created",
        &[cohort_id: &1.id, type: &1.type, name: &1.name, by: user.id]
      )
      |> Athena.Learning.notify_messaging_contacts_changed()
    else
      Audit.warning("cohort.create_refused", by: user.id)
      {:error, :forbidden}
    end
  end

  defp do_create_cohort(user, attrs) do
    result =
      %Cohort{owner_id: user.id}
      |> Repo.preload(:instructors)
      |> Cohort.changeset(attrs)
      |> put_instructors(attrs["instructor_ids"] || attrs[:instructor_ids])
      |> Repo.insert()

    case result do
      {:ok, cohort} ->
        safe_sync(fn -> sync_new_cohort_participants(cohort) end)
        result

      error ->
        error
    end
  end

  defp sync_new_cohort_participants(cohort) do
    {:ok, _conversation} = Messaging.ensure_cohort_conversation(cohort)

    Enum.each(
      cohort.instructors,
      &Messaging.add_cohort_participant(cohort.id, &1.owner_id)
    )
  end

  @doc """
  Updates an existing cohort.

  If `instructor_ids` is provided, it completely replaces the current list of instructors.
  """
  @spec update_cohort(map(), Cohort.t(), map()) ::
          {:ok, Cohort.t()} | {:error, Ecto.Changeset.t()} | {:error, :forbidden}
  def update_cohort(user, %Cohort{} = cohort, attrs) do
    if Identity.can?(user, "cohorts.update", cohort) do
      cohort
      |> do_update_cohort(attrs)
      |> Audit.on_ok(
        "cohort.updated",
        &[cohort_id: &1.id, type: &1.type, name: &1.name, by: user.id]
      )
      |> Athena.Learning.notify_messaging_contacts_changed()
    else
      Audit.warning("cohort.update_refused", cohort_id: cohort.id, by: user.id)
      {:error, :forbidden}
    end
  end

  @doc "Changes chat settings for a group the user is allowed to manage."
  def update_cohort_chat_settings(user, %Cohort{id: id}, attrs) do
    with %Cohort{} = cohort <- Repo.get(Cohort, id),
         true <- can_manage_cohort_processes?(user, cohort) do
      cohort
      |> Cohort.chat_settings_changeset(attrs)
      |> Repo.update()
      |> Audit.on_ok(
        "cohort.chat_settings_updated",
        &[cohort_id: &1.id, mode: &1.chat_mode, by: user.id]
      )
      |> Athena.Learning.notify_messaging_contacts_changed()
    else
      _ -> {:error, :forbidden}
    end
  end

  @doc "Checks who may write in the group's chat using the current settings."
  def cohort_chat_sending_allowed?(_account_id, nil), do: false

  def cohort_chat_sending_allowed?(account_id, cohort_id) do
    case Repo.one(from(c in Cohort, where: c.id == ^cohort_id, select: c.chat_mode)) do
      :participants -> true
      :instructors -> instructor_of_cohort?(account_id, cohort_id)
      _ -> false
    end
  end

  defp do_update_cohort(cohort, attrs) do
    preloaded_cohort = Repo.preload(cohort, :instructors)
    old_instructor_account_ids = Enum.map(preloaded_cohort.instructors, & &1.owner_id)

    result =
      preloaded_cohort
      |> Cohort.changeset(attrs)
      |> put_instructors(attrs["instructor_ids"] || attrs[:instructor_ids])
      |> Repo.update()

    case result do
      {:ok, updated} ->
        safe_sync(fn ->
          sync_cohort_instructor_participants(updated, old_instructor_account_ids)
        end)

        result

      error ->
        error
    end
  end

  @doc false
  defp sync_cohort_instructor_participants(cohort, old_instructor_account_ids) do
    new_ids = cohort.instructors |> Enum.map(& &1.owner_id) |> MapSet.new()
    old_ids = MapSet.new(old_instructor_account_ids)

    new_ids
    |> MapSet.difference(old_ids)
    |> Enum.each(&Messaging.add_cohort_participant(cohort.id, &1))

    old_ids
    |> MapSet.difference(new_ids)
    |> Enum.each(&Messaging.remove_cohort_participant(cohort.id, &1))
  end

  @doc false
  defp safe_sync(fun) do
    fun.()
  rescue
    e ->
      Logger.error(
        "[Cohorts] messenger sync failed: " <> Exception.format(:error, e, __STACKTRACE__)
      )
  end

  @doc """
  Deletes a cohort.
  Only true owners or global admins can delete.
  """
  @spec delete_cohort(map(), Cohort.t()) :: {:ok, Cohort.t()} | {:error, Ecto.Changeset.t()}
  def delete_cohort(user, %Cohort{} = cohort) do
    if Identity.can?(user, "cohorts.delete", cohort) do
      cohort
      |> Repo.delete()
      |> Audit.on_ok("cohort.deleted", &[cohort_id: &1.id, type: &1.type, by: user.id])
      |> Athena.Learning.notify_messaging_contacts_changed()
    else
      Audit.warning("cohort.delete_refused", cohort_id: cohort.id, by: user.id)
      {:error, :forbidden}
    end
  end

  @doc """
  (2b) Can a user add students, assign courses, and change overrides?
  Requires the "update" permission for the cohort's own kind - "teams.update"
  for a `:team` cohort, "cohorts.update" for an `:academic` one - either as
  owner or co-instructor.
  """
  def can_manage_cohort_processes?(user, cohort) do
    permission = update_permission(cohort)

    if Identity.can?(user, permission) do
      if Identity.can?(user, permission, cohort) do
        true
      else
        co_instructor?(user, cohort)
      end
    else
      false
    end
  end

  @doc """
  (2a) Can a user simply view the cohort and schedule?
  Requires the "read" permission for the cohort's own kind - "teams.read"
  for a `:team` cohort, "cohorts.read" for an `:academic` one - either as
  owner or co-instructor.
  """
  def can_view_cohort_processes?(user, cohort) do
    permission = read_permission(cohort)

    if Identity.can?(user, permission) do
      if Identity.can?(user, permission, cohort) do
        true
      else
        co_instructor?(user, cohort)
      end
    else
      false
    end
  end

  @doc false
  def read_permission(%Cohort{type: :team}), do: "teams.read"
  def read_permission(%Cohort{}), do: "cohorts.read"

  @doc false
  def update_permission(%Cohort{type: :team}), do: "teams.update"
  def update_permission(%Cohort{}), do: "cohorts.update"

  @doc false
  defp co_instructor?(user, cohort) do
    query =
      from ci in CohortInstructor,
        join: i in Instructor,
        on: ci.instructor_id == i.id,
        where: ci.cohort_id == ^cohort.id and i.owner_id == ^user.id

    Repo.exists?(query)
  end

  @doc false
  # Academic cohorts and team cohorts are gated by separate permissions
  # ("cohorts.read"/"teams.read"), each with its own independent "own_only"
  # policy - a user can hold either, both, or neither, so the visible set is
  # the union of whichever per-type conditions actually apply, not a single
  # permission check for the whole query.
  defp scope_cohort_reads(query, user) do
    conditions =
      [{"cohorts.read", :academic}, {"teams.read", :team}]
      |> Enum.map(fn {permission, type} -> cohort_type_condition(user, permission, type) end)
      |> Enum.reject(&is_nil/1)

    case conditions do
      [] -> from c in query, where: false
      [condition] -> from c in query, where: ^condition
      [condition_1, condition_2] -> from c in query, where: ^dynamic(^condition_1 or ^condition_2)
    end
  end

  defp cohort_type_condition(user, permission, type) do
    if Identity.can?(user, permission) do
      policies = Map.get(user.role.policies || %{}, permission, [])

      if "own_only" in policies do
        instructor_cohort_ids =
          from ci in CohortInstructor,
            join: i in Instructor,
            on: ci.instructor_id == i.id,
            where: i.owner_id == ^user.id,
            select: ci.cohort_id

        dynamic(
          [c],
          c.type == ^type and
            (c.owner_id == ^user.id or c.id in subquery(instructor_cohort_ids))
        )
      else
        dynamic([c], c.type == ^type)
      end
    end
  end

  @doc false
  defp put_instructors(changeset, nil), do: changeset

  defp put_instructors(changeset, ids) when is_list(ids) do
    clean_ids = Enum.reject(ids, &(&1 == ""))
    instructors = Repo.all(from i in Instructor, where: i.id in ^clean_ids)
    Ecto.Changeset.put_assoc(changeset, :instructors, instructors)
  end

  @doc """
  Retrieves a paginated list of students enrolled in a specific cohort.
  """
  @spec list_cohort_memberships(String.t(), map()) ::
          {:ok, {[CohortMembership.t()], Flop.Meta.t()}} | {:error, Flop.Meta.t()}
  def list_cohort_memberships(cohort_id, params \\ %{}) do
    case CohortMembership
         |> where(cohort_id: ^cohort_id)
         |> join(:left, [m], a in Athena.Identity.Account, on: a.id == m.account_id, as: :account)
         |> join(:left, [account: a], p in assoc(a, :profile), as: :profile)
         |> Flop.validate_and_run(params, for: CohortMembership) do
      {:ok, {memberships, meta}} ->
        {:ok, {enrich_memberships_with_accounts(memberships), meta}}

      error ->
        error
    end
  end

  @doc """
  Gets a specific cohort membership by ID.
  """
  @spec get_cohort_membership!(String.t()) :: CohortMembership.t()
  def get_cohort_membership!(id) do
    Repo.get!(CohortMembership, id)
    |> enrich_memberships_with_accounts()
  end

  # вверху модуля, где алиасы
  alias Athena.Learning.{
    Cohort,
    Instructor,
    CohortMembership,
    CohortInstructor,
    Instructors,
    Enrollment
  }

  alias Athena.{Identity, Content, Messaging}

  @doc """
  Adds a student account to a cohort.

  Prevents enrollment if the student already has access to any course
  that this cohort is currently enrolled in (via another cohort or individual enrollment).
  """
  @spec add_student_to_cohort(map(), String.t(), String.t()) ::
          {:ok, CohortMembership.t()}
          | {:error, Ecto.Changeset.t()}
          | {:error, String.t()}
          | {:error, :forbidden}
  def add_student_to_cohort(user, cohort_id, account_id) do
    cohort = Repo.get!(Cohort, cohort_id)

    with :ok <- check_cohort_manage_rights(user, cohort),
         :ok <- validate_no_student_overlap(cohort_id, account_id) do
      cohort_id
      |> finish_add_student(account_id)
      |> Audit.on_ok(
        "cohort.student_added",
        &[cohort_id: &1.cohort_id, account_id: &1.account_id, by: user.id]
      )
      |> Athena.Learning.notify_messaging_contacts_changed()
    end
  end

  @doc false
  defp finish_add_student(cohort_id, account_id) do
    case do_insert_membership(cohort_id, account_id) do
      {:ok, _membership} = result ->
        safe_sync(fn -> Messaging.add_cohort_participant(cohort_id, account_id) end)
        result

      error ->
        error
    end
  end

  @doc false
  defp check_cohort_manage_rights(user, cohort) do
    if can_manage_cohort_processes?(user, cohort), do: :ok, else: {:error, :forbidden}
  end

  @doc false
  defp validate_no_student_overlap(cohort_id, account_id) do
    enrolled_course_ids =
      from(e in Enrollment,
        where: e.cohort_id == ^cohort_id and e.status != :dropped,
        select: e.course_id
      )
      |> Repo.all()

    if enrolled_course_ids == [] do
      :ok
    else
      overlapping_course_ids =
        find_overlapping_courses(account_id, enrolled_course_ids, cohort_id)

      check_overlapping_results(overlapping_course_ids)
    end
  end

  @doc false
  defp check_overlapping_results([]), do: :ok

  defp check_overlapping_results(overlapping_course_ids) do
    course_titles =
      from(c in Content.Course,
        where: c.id in ^overlapping_course_ids,
        select: c.title
      )
      |> Repo.all()
      |> Enum.join(", ")

    {:error,
     "Cannot add student: they already have access to course(s): #{course_titles} through other enrollment(s)"}
  end

  @doc false
  defp find_overlapping_courses(account_id, course_ids, current_cohort_id) do
    individual_courses =
      from(e in Enrollment,
        where:
          e.account_id == ^account_id and
            e.course_id in ^course_ids and
            e.status != :dropped,
        select: e.course_id
      )
      |> Repo.all()

    other_cohort_courses =
      from(cm in CohortMembership,
        join: e in Enrollment,
        on: e.cohort_id == cm.cohort_id,
        where:
          cm.account_id == ^account_id and
            cm.cohort_id != ^current_cohort_id and
            e.course_id in ^course_ids and
            e.status != :dropped,
        select: e.course_id,
        distinct: true
      )
      |> Repo.all()

    Enum.uniq(individual_courses ++ other_cohort_courses)
  end

  @doc false
  defp do_insert_membership(cohort_id, account_id) do
    %CohortMembership{}
    |> CohortMembership.changeset(%{cohort_id: cohort_id, account_id: account_id})
    |> Repo.insert()
  end

  @doc """
  Removes a student account from a cohort.
  """
  @spec remove_student_from_cohort(map(), CohortMembership.t()) ::
          {:ok, CohortMembership.t()} | {:error, Ecto.Changeset.t()}
  def remove_student_from_cohort(user, %CohortMembership{} = membership) do
    cohort = Repo.get!(Cohort, membership.cohort_id)

    if can_manage_cohort_processes?(user, cohort) do
      case Repo.delete(membership) do
        {:ok, deleted} = result ->
          safe_sync(fn ->
            Messaging.remove_cohort_participant(deleted.cohort_id, deleted.account_id)
          end)

          Audit.event("cohort.student_removed",
            cohort_id: deleted.cohort_id,
            account_id: deleted.account_id,
            by: user.id
          )

          Athena.Learning.notify_messaging_contacts_changed(result)

        error ->
          error
      end
    else
      Audit.warning("cohort.student_remove_refused",
        cohort_id: membership.cohort_id,
        by: user.id
      )

      {:error, :forbidden}
    end
  end

  @doc """
  Returns a map of `%{cohort_id => Cohort}` for bulk enrichment across
  contexts. Unscoped by design (mirrors `Identity.get_accounts_map/1`) – a
  cohort chat participant must see the cohort's name regardless of whether
  they hold the `"cohorts.read"` permission.
  """
  @spec get_cohorts_map([String.t()]) :: %{String.t() => Cohort.t()}
  def get_cohorts_map(ids) when is_list(ids) do
    Cohort
    |> where([c], c.id in ^ids)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  @doc """
  Retrieves a simplified list of cohorts for dropdown menus.
  Returns `[{"Cohort Name", "cohort_id"}, ...]`.
  """
  def get_cohort_options(user) do
    from(c in Cohort)
    |> scope_cohort_reads(user)
    |> select([c], {c.name, c.id})
    |> order_by([c], asc: c.name)
    |> Repo.all()
  end

  @doc """
  Cohort ids where `account_id` is a listed instructor (via `CohortInstructor`
  + `Instructor.owner_id`). Unscoped by `cohorts.read`/`teams.read` – mirrors
  `co_instructor?/2`'s join, exposed publicly so other contexts can reuse it
  instead of re-deriving the join.
  """
  @spec list_instructed_cohort_ids(String.t()) :: [String.t()]
  def list_instructed_cohort_ids(account_id) do
    instructed_cohort_ids(account_id) |> Repo.all()
  end

  defp instructed_cohort_ids(account_id) do
    from(ci in CohortInstructor,
      join: i in Instructor,
      on: ci.instructor_id == i.id,
      where: i.owner_id == ^account_id,
      select: ci.cohort_id
    )
  end

  @doc "Is `account_id` a listed instructor of `cohort_id`? Unscoped by ACL."
  @spec instructor_of_cohort?(String.t(), String.t()) :: boolean()
  def instructor_of_cohort?(account_id, cohort_id) do
    cohort_id in list_instructed_cohort_ids(account_id)
  end

  @doc """
  Cohort ids `account_id` is a *member* of (student side), via
  `CohortMembership.account_id`. Unscoped by ACL – mirrors
  `get_cohorts_map/1`'s "unscoped by design" precedent, since audience
  scoping for a personal feed must not depend on `cohorts.read`.
  """
  @spec list_member_cohort_ids(String.t()) :: [String.t()]
  def list_member_cohort_ids(account_id) do
    member_cohort_ids(account_id) |> Repo.all()
  end

  defp member_cohort_ids(account_id) do
    from(cm in CohortMembership, where: cm.account_id == ^account_id, select: cm.cohort_id)
  end

  @doc "Query for accounts connected by a current cohort or team assignment."
  def messaging_contact_ids(account_id, mode) when mode in [:learning, :instructors] do
    member_cohorts = member_cohort_ids(account_id)
    instructed_cohorts = instructed_cohort_ids(account_id)

    instructors =
      from(ci in CohortInstructor,
        join: i in Instructor,
        on: ci.instructor_id == i.id,
        where: ci.cohort_id in subquery(member_cohorts),
        select: %{account_id: i.owner_id}
      )

    student_cohorts =
      if mode == :learning,
        do: union(instructed_cohorts, ^member_cohorts),
        else: instructed_cohorts

    students =
      from(m in CohortMembership,
        where: m.cohort_id in subquery(student_cohorts),
        select: %{account_id: m.account_id}
      )

    union(instructors, ^students)
  end

  @doc """
  Academic cohorts (never teams) that each of `account_ids` is a member
  of, as `%{account_id => [cohort_name]}`. Accounts in no academic cohort
  are simply absent from the map, so callers render nothing for them.

  Unscoped by ACL for the same reason as `list_member_cohort_ids/1`: it
  only exposes cohort *names* alongside a roster the caller already sees
  (the public competition leaderboard).
  """
  @spec academic_cohort_names_by_account([String.t()]) :: %{String.t() => [String.t()]}
  def academic_cohort_names_by_account([]), do: %{}

  def academic_cohort_names_by_account(account_ids) when is_list(account_ids) do
    from(cm in CohortMembership,
      join: c in Cohort,
      on: c.id == cm.cohort_id,
      where: cm.account_id in ^account_ids and c.type == :academic,
      order_by: [asc: c.name],
      select: {cm.account_id, c.name}
    )
    |> Repo.all()
    |> Enum.group_by(fn {account_id, _name} -> account_id end, fn {_id, name} -> name end)
  end

  @doc """
  Cohorts matching `query` (by name, case-insensitive substring) that
  `user` may post an announcement to: every cohort if `user` holds the
  "admin" bypass, else only cohorts they instruct. Capped at 10 results
  for autocomplete use – mirrors `Identity.search_accounts/1`'s shape
  (`MembershipFormComponent`'s "search student by login" box), used here
  for "search cohort by name" since the plain dropdown got unwieldy once
  a school has many cohorts.

  Deliberately NOT gated by `cohorts.read`/`teams.read` (an instructor
  with `announcements.create` but no cohort-management permission must
  still be able to find their own cohorts here) – mirrors
  `get_cohorts_map/1`'s unscoped-by-design precedent rather than
  `get_cohort_options/1` (which IS gated by `cohorts.read`/`teams.read`
  and is wrong for this purpose).
  """
  @spec search_postable_cohorts(map(), String.t()) :: [Cohort.t()]
  def search_postable_cohorts(user, query) when is_binary(query) do
    base =
      from(c in Cohort,
        where: ilike(c.name, ^"%#{query}%"),
        order_by: [asc: c.name],
        limit: 10
      )

    scoped =
      if Identity.can?(user, "admin") do
        base
      else
        ids = list_instructed_cohort_ids(user.id)
        where(base, [c], c.id in ^ids)
      end

    Repo.all(scoped)
  end

  @doc false
  defp enrich_memberships_with_accounts(%CohortMembership{} = membership) do
    [enriched] = enrich_memberships_with_accounts([membership])
    enriched
  end

  defp enrich_memberships_with_accounts([]), do: []

  defp enrich_memberships_with_accounts(memberships) do
    account_ids = Enum.map(memberships, & &1.account_id) |> Enum.uniq()
    accounts_map = Identity.get_accounts_map(account_ids)

    Enum.map(memberships, fn membership ->
      %{membership | account: Map.get(accounts_map, membership.account_id)}
    end)
  end

  @doc false
  defp enrich_cohorts(%Cohort{} = cohort) do
    %{cohort | instructors: Instructors.enrich_with_accounts(cohort.instructors)}
  end

  # One accounts query for the instructors of every cohort in the list,
  # instead of one per cohort.
  defp enrich_cohorts(cohorts) when is_list(cohorts) do
    enriched =
      cohorts
      |> Enum.flat_map(&loaded_instructors/1)
      |> Instructors.enrich_with_accounts()
      |> Map.new(&{&1.id, &1})

    Enum.map(cohorts, fn cohort ->
      case cohort.instructors do
        instructors when is_list(instructors) ->
          %{cohort | instructors: Enum.map(instructors, &Map.get(enriched, &1.id, &1))}

        _not_loaded ->
          cohort
      end
    end)
  end

  defp loaded_instructors(%Cohort{instructors: instructors}) when is_list(instructors),
    do: instructors

  defp loaded_instructors(_cohort), do: []
end
