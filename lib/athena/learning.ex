defmodule Athena.Learning do
  @moduledoc """
  Public API for the Learning context.

  Delegates operations to specialized internal modules:
  - `Instructors`: Instructor profile management and search.
  - `Cohorts`: Cohort (group) CRUD and student memberships.
  - `Enrollments`: Assigning cohorts or students to courses.
  - `Submissions`: Managing, creating, and retrieving student answers and task submissions.
  - `Progress`: Tracking completed blocks and enforcing access rules (high watermark / retrograde locks).
  - `Evaluator`: Auto-grading and synchronous evaluation of student submissions.
  - `TestRuns`: Instructor "test run" preview sessions in the course builder.
  """

  alias Athena.Identity

  alias Athena.Learning.{
    BlockAccess,
    Instructors,
    Cohort,
    Cohorts,
    Enrollments,
    Submissions,
    Progress,
    Evaluator,
    Schedules,
    DraftCache,
    LeaderboardCache,
    Gradebook,
    TestRuns
  }

  defdelegate can_download_submission_media?(user, key), to: Athena.Learning.Submissions
  defdelegate can_upload_submission_media?(user, course_id), to: Athena.Learning.Submissions
  defdelegate can_download_exam_media?(user, key), to: Athena.Learning.Submissions
  defdelegate media_block_access(user, course_id), to: Athena.Learning.BlockAccess
  defdelegate audit_storage_links(), to: Athena.Learning.Submissions

  defdelegate policy_visible_blocks(blocks, section, user, overrides, opts),
    to: Athena.Learning.BlockAccess

  defdelegate effective_completed_block_ids(blocks, user, team_id, opts \\ []), to: Progress

  defdelegate course_block_access(user, course_id), to: Athena.Learning.BlockAccess

  defdelegate visible_blocks(blocks, completed_ids), to: Athena.Learning.BlockAccess

  defdelegate list_instructors(user, params \\ %{}), to: Instructors
  defdelegate list_all_instructors(user), to: Instructors
  defdelegate search_instructors(user, search_query, limit \\ 10), to: Instructors
  defdelegate get_instructor(user, id), to: Instructors
  defdelegate get_instructor_by_account(account_id), to: Instructors
  defdelegate create_instructor(user, attrs), to: Instructors
  defdelegate update_instructor(user, instructor, attrs), to: Instructors
  defdelegate delete_instructor(user, instructor), to: Instructors

  defdelegate list_cohorts(user, params \\ %{}, opts \\ []), to: Cohorts
  defdelegate get_cohort(user, id), to: Cohorts
  defdelegate get_cohorts_map(ids), to: Cohorts
  defdelegate list_cohorts_for_course(user, course_id), to: Cohorts
  defdelegate create_cohort(user, attrs), to: Cohorts
  defdelegate update_cohort_chat_settings(user, cohort, attrs), to: Cohorts
  defdelegate cohort_chat_sending_allowed?(account_id, cohort_id), to: Cohorts
  defdelegate update_cohort(user, cohort, attrs), to: Cohorts
  defdelegate delete_cohort(user, cohort), to: Cohorts
  defdelegate get_cohort_options(user), to: Cohorts
  defdelegate list_instructed_cohort_ids(account_id), to: Cohorts
  defdelegate messaging_contact_ids(account_id, mode), to: Cohorts

  @doc "Subscribes to changes in the learning assignments used by messaging policy."
  def subscribe_to_messaging_contact_updates do
    Phoenix.PubSub.subscribe(Athena.PubSub, "learning:messaging_contacts")
  end

  @doc false
  def notify_messaging_contacts_changed({:ok, _} = result) do
    Phoenix.PubSub.broadcast(
      Athena.PubSub,
      "learning:messaging_contacts",
      :messaging_contacts_changed
    )

    result
  end

  def notify_messaging_contacts_changed(result), do: result

  defdelegate instructor_of_cohort?(account_id, cohort_id), to: Cohorts
  defdelegate list_member_cohort_ids(account_id), to: Cohorts
  defdelegate academic_cohort_names_by_account(account_ids), to: Cohorts
  defdelegate search_postable_cohorts(user, query), to: Cohorts

  defdelegate list_cohort_memberships(cohort_id, params \\ %{}), to: Cohorts
  defdelegate get_cohort_membership!(id), to: Cohorts
  defdelegate add_student_to_cohort(user, cohort_id, account_id), to: Cohorts
  defdelegate remove_student_from_cohort(user, membership), to: Cohorts
  defdelegate can_manage_cohort_processes?(user, cohort), to: Cohorts
  defdelegate can_view_cohort_processes?(user, cohort), to: Cohorts
  defdelegate read_permission(cohort), to: Cohorts
  defdelegate update_permission(cohort), to: Cohorts

  defdelegate list_cohort_enrollments(user, cohort_id, params \\ %{}), to: Enrollments
  defdelegate get_enrollment!(user, id), to: Enrollments
  defdelegate enroll_cohort(user, cohort_id, course_id, status \\ :active), to: Enrollments
  defdelegate enroll_account(user, account_id, course_id, status \\ :active), to: Enrollments
  defdelegate update_enrollment(user, enrollment, attrs), to: Enrollments
  defdelegate delete_enrollment(user, enrollment), to: Enrollments
  defdelegate list_student_enrollments(account_id), to: Enrollments
  defdelegate list_account_enrollments(user, course_id), to: Enrollments
  defdelegate has_access?(account_id, course_id), to: Enrollments
  defdelegate get_user_cohort_for_course(account_id, course_id), to: Enrollments
  defdelegate get_academic_cohort_for_course(account_id, course_id), to: Enrollments

  @doc """
  The cohort a student takes `course_id` in, as the triple every
  course-facing LiveView needs: `{cohort, cohort_id, team_id}`.

  `cohort_id` identifies the group for schedule overrides and engagement,
  and is set for any cohort. `team_id` is the same id but **only** for a
  `:team` cohort - the competition case, where progress and submissions
  belong to the team rather than the member - and `nil` otherwise, so it
  can be passed straight to the `cohort_id` argument of
  `accessible_section_ids/6`, `completed_block_ids/3`,
  `get_latest_submissions/3` and friends. Keeping the two apart in one
  place is what stops an academic group from accidentally sharing one
  student's progress with the rest of the class.
  """
  @spec resolve_course_cohort(String.t(), String.t()) ::
          {Cohort.t() | nil, String.t() | nil, String.t() | nil}
  def resolve_course_cohort(account_id, course_id) do
    case get_user_cohort_for_course(account_id, course_id) do
      nil -> {nil, nil, nil}
      %Cohort{type: :team} = cohort -> {cohort, cohort.id, cohort.id}
      cohort -> {cohort, cohort.id, nil}
    end
  end

  defdelegate list_submissions(user, params \\ %{}), to: Submissions
  defdelegate get_submission(account_id, block_id, cohort_id \\ nil), to: Submissions

  def create_submission(user, attrs) do
    Submissions.create_submission(user, attrs)
    |> notify_submission_subscribers()
  end

  def update_submission(user, submission, attrs) do
    Submissions.update_submission(user, submission, attrs)
    |> check_completion()
    |> notify_submission_subscribers()
  end

  # Grading (this is the ACL-gated, teacher-facing update – as opposed to
  # system_update_submission/2, which also serves ~15 unrelated internal
  # transitions like :processing/:pending and test-code runs) may be the
  # first time a block's real, human-reviewed score exists. Recheck
  # completion here so blocks that need manual review – file_assignment
  # gates, or an exam a teacher grades by hand – actually complete once
  # they're graded, instead of only ever being checked once, synchronously,
  # back when the submission was first created and had no score yet.
  defp check_completion({:ok, submission} = result) do
    Progress.maybe_complete_from_submission(submission)
    result
  end

  defp check_completion(result), do: result

  def system_update_submission(submission, attrs) do
    Submissions.system_update_submission(submission, attrs)
    |> notify_submission_subscribers()
  end

  @doc "Submits the exam on behalf of the student currently taking it."
  def submit_exam(submission_id, account_id) do
    finish_exam(submission_id, {:student, account_id})
  end

  @doc "Submits a timed-out exam from its scheduled job."
  def expire_exam(submission_id) do
    finish_exam(submission_id, :deadline)
  end

  defp finish_exam(submission_id, trigger) do
    case Submissions.finish_exam(submission_id, trigger) do
      {:ok, {:finished, submission}} ->
        Athena.Engagement.close_exam_proctoring(submission.id)
        Progress.maybe_complete_from_submission(submission)
        notify_submission_subscribers({:ok, submission})

      other ->
        other
    end
  end

  defdelegate get_latest_submissions(account_id, block_ids, cohort_id \\ nil, opts \\ []),
    to: Submissions

  defdelegate get_feedback_map(account_id, block_ids, cohort_id \\ nil), to: Submissions
  defdelegate get_submission!(user, id), to: Submissions

  @doc """
  The team leaderboard of a competition course, shared between viewers for
  a few seconds (see `Athena.Learning.LeaderboardCache`).
  """
  @spec get_team_leaderboard(String.t()) :: [map()]
  def get_team_leaderboard(course_id) do
    LeaderboardCache.fetch(course_id, fn -> Submissions.get_team_leaderboard(course_id) end)
  end

  @doc """
  Tells every leaderboard of `course_id` to reload, dropping the cached
  board first so they all see the change.
  """
  @spec broadcast_leaderboard_update(String.t()) :: :ok
  def broadcast_leaderboard_update(course_id) do
    LeaderboardCache.invalidate(course_id)
    Phoenix.PubSub.broadcast(Athena.PubSub, "leaderboard:#{course_id}", :update_leaderboard)
  end

  defdelegate list_group_submissions_for_block(cohort_id, block_id), to: Submissions
  defdelegate delete_submission_with_rollback(user, submission), to: Submissions
  defdelegate save_draft(user, block_id, content, cohort_id \\ nil, opts \\ []), to: Submissions
  defdelegate discard_draft(user, block_id, cohort_id \\ nil, opts \\ []), to: Submissions
  defdelegate current_draft?(user_id, block_id, cohort_id, id), to: Submissions
  defdelegate submission_locks(account_id, block_ids, cohort_id \\ nil), to: Submissions
  defdelegate get_draft(user_id, block_id, cohort_id \\ nil), to: Submissions
  defdelegate get_drafts(user_id, block_ids, cohort_id \\ nil), to: Submissions
  defdelegate clear_draft(user_id, block_id, cohort_id \\ nil), to: Submissions
  defdelegate enqueue_code_execution(submission), to: Submissions
  defdelegate enqueue_exam_code(submission, account_id), to: Submissions
  defdelegate test_code(user, block, code, opts \\ []), to: Submissions

  defdelegate start_exam_submission(account_id, exam_block_id, cohort_id, time_limit_seconds),
    to: Submissions

  @doc """
  Saves a question submission and broadcasts the update via PubSub
  for real-time grading monitoring.
  """
  def save_question_submission(
        parent_submission,
        account_id,
        question_block_id,
        cohort_id,
        answer_content
      ) do
    Submissions.save_question_submission(
      parent_submission,
      account_id,
      question_block_id,
      cohort_id,
      answer_content
    )
    |> notify_submission_subscribers()
  end

  defdelegate get_active_exam_submission(account_id, exam_block_id), to: Submissions
  defdelegate get_child_submissions(parent_submission_id), to: Submissions

  defdelegate touch_exam_heartbeat(submission_id), to: Submissions
  defdelegate release_exam_attempt(submission_id), to: Submissions
  defdelegate exam_lock_held?(submission, now), to: Submissions

  @doc """
  Gets an active exam attempt or creates a new one. A new attempt is
  broadcast so the Grading dashboard updates in real time;
  reopening an attempt in progress (every exam page load) changes nothing
  and broadcasts nothing.

  Rechecks enrollment, course/block consistency, visibility, schedule and
  progression on every call. Team, time limit and config are resolved from
  persisted data; the last three arguments are retained for compatibility
  with existing callers and cannot override those server-owned values.

  `{:taken_by_teammate, sub}` passes straight through unbroadcast - a
  competition team shares one attempt, and being told it is someone
  else's turn changed nothing in the database.
  """
  def get_or_create_exam_attempt(
        course_id,
        account_id,
        exam_block_id,
        block_type,
        _cohort_id,
        _time_limit_sec,
        _exam_config
      ) do
    with {:ok, account_id} <- Ecto.UUID.cast(account_id),
         {:ok, %{status: :active} = user} <- Identity.get_account(account_id),
         {:ok, block, team_id} <-
           BlockAccess.fetch_interactive_block(user, course_id, exam_block_id),
         true <- block.type in [:quiz_exam, :ticket_exam] and block.type == block_type do
      fetch_exam_attempt(course_id, user.id, block, team_id)
    else
      _ -> {:error, :forbidden}
    end
  end

  defp fetch_exam_attempt(course_id, account_id, block, team_id) do
    case Submissions.fetch_or_create_exam_attempt(
           course_id,
           account_id,
           block.id,
           block.type,
           team_id,
           exam_time_limit_sec(block),
           block.content
         ) do
      {:existing, submission} ->
        {:ok, submission}

      {:created, submission} ->
        notify_submission_subscribers({:ok, submission})

      other ->
        other
    end
  end

  defp exam_time_limit_sec(block) do
    case (block.content || %{})["time_limit"] do
      minutes when is_integer(minutes) ->
        minutes * 60

      minutes when is_binary(minutes) ->
        case Integer.parse(minutes) do
          {value, _} -> value * 60
          :error -> 3600
        end

      _ ->
        3600
    end
  end

  defdelegate complete_button_gate(user, course_id, section_id, block_id), to: Progress

  defdelegate mark_completed(account_id, block_id, cohort_id \\ nil), to: Progress
  defdelegate completed_block_ids(account_id, section_id, cohort_id \\ nil), to: Progress
  defdelegate completed_block_ids_by_account(account_ids, block_ids, team_id), to: Progress

  defdelegate build_gradebook(cohort, course_id, filters \\ %{}), to: Gradebook, as: :build
  defdelegate last_activity(account_id), to: Progress
  defdelegate course_progress(account_id, course_id, cohort_id \\ nil), to: Progress
  defdelegate course_progress_batch(account_id, enrollments), to: Progress
  defdelegate team_id_for_enrollment(enrollment), to: Progress
  defdelegate block_solved?(block, submission), to: Progress
  defdelegate maybe_complete_from_submission(submission), to: Progress

  defdelegate accessible_section_ids(
                user,
                course_id,
                linear_sections,
                overrides,
                cohort_id \\ nil,
                opts \\ []
              ),
              to: Progress

  defdelegate evaluate_sync(submission), to: Evaluator

  defdelegate get_student_overrides(account_id, course_id, cohort_id), to: Schedules
  defdelegate list_cohort_course_overrides(cohort_id, course_id), to: Schedules
  defdelegate list_upcoming_deadlines(account_id, opts \\ []), to: Schedules
  defdelegate set_override(user, cohort, course, attrs), to: Schedules
  defdelegate clear_override(user, cohort, course, resource_type, resource_id), to: Schedules

  @doc "Returns the shared editor revision for one account/team and block."
  defdelegate draft_revision(account_id, cohort_id, block_id), to: DraftCache, as: :revision

  defdelegate subscribe_to_draft_updates(cohort_id, block_id), to: DraftCache

  defdelegate start_test_run(instructor, course_id, section_id), to: TestRuns, as: :start

  defdelegate start_library_block_test_run(instructor, library_block_id, opts \\ []),
    to: TestRuns,
    as: :start_library_block

  defdelegate cleanup_test_run(test_run_session), to: TestRuns, as: :cleanup

  defp notify_submission_subscribers({:ok, submission} = result) do
    Phoenix.PubSub.broadcast(
      Athena.PubSub,
      "submission:#{submission.account_id}:#{submission.block_id}",
      {:submission_updated, submission}
    )

    # The grading list and gamification only care about real attempts: a
    # code test run (`is_test_run`, flipped to :processing and back to
    # :draft) and the transient :processing step of a real run would only
    # make every open grading screen reload for nothing.
    if grading_relevant?(submission) do
      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "grading:updates",
        {:submission_changed, submission}
      )
    end

    notify_team_of_submission(submission)

    result
  end

  defp notify_submission_subscribers(result), do: result

  # A team's work is one shared row, so every member's player has to hear
  # about it - not only whoever happened to press the button. Broadcasting
  # here rather than from the LiveViews is what makes that true for the
  # paths no LiveView drives: the code execution worker, an instructor
  # grading from the grading screen, an exam auto-scored on timeout.
  defp notify_team_of_submission(%{cohort_id: nil}), do: :ok

  defp notify_team_of_submission(%{cohort_id: cohort_id} = submission) do
    Phoenix.PubSub.broadcast(
      Athena.PubSub,
      "team_progress:#{cohort_id}",
      :team_progress_updated
    )

    # Only a finished attempt can move a team's rank; the :pending and
    # :processing steps would just drop the cached board for nothing.
    if grading_relevant?(submission) do
      with {:ok, course_id} <- Progress.course_id_for_block(submission.block_id) do
        broadcast_leaderboard_update(course_id)
      end
    end

    :ok
  end

  defp grading_relevant?(%{status: status}) when status in [:draft, :processing], do: false
  defp grading_relevant?(%{content: %{"is_test_run" => true}}), do: false
  defp grading_relevant?(_submission), do: true
end
