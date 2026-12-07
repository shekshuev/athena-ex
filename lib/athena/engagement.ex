defmodule Athena.Engagement do
  @moduledoc """
  Public API for the Engagement context.

  Collects semantic, business-meaningful telemetry about how students move
  through course content (dwell time, scroll depth, video controls, pasted
  answers, backtracking to earlier material, ...) and turns it into metrics a
  teacher can act on and a researcher can analyze - never raw pointer/keystroke
  data.

  Delegates to specialized internal modules:
  - `Events`: recording raw telemetry and reading raw timelines.
  - `Metrics`: turning raw events into the metric catalog (per block type,
    per section, per cohort/student).
  - `BlockStats`: warm, incrementally-updated per-(cohort, block) running
    statistics, used both for nudge decisions and for live dashboard reads -
    without ever issuing a query per incoming event.
  - `ProctoringMonitor`: warm, per-exam-attempt academic-integrity signal
    counts (focus loss, PrintScreen, copy/cut attempts, paste ratio,
    answer-change rate, ...), accumulated in memory during a timed
    `quiz_exam`/`ticket_exam` attempt.
  - `ExamIntegrityStats`: warm, per-(cohort, exam block) record of a few
    behavioral rates, so a student's rate can be judged against the others
    sitting the same exam (typical value and spread), not a flat number.
  - `Proctoring`: turns a `ProctoringMonitor` reading (plus an
    `ExamIntegrityStats` lookup) into the risk-level fields persisted on a
    submission, and the summary read back out of them.
  """

  alias Athena.Engagement.{
    Events,
    BlockStats,
    Metrics,
    Proctoring,
    ProctoringMonitor,
    Purges
  }

  @doc """
  Records one batch of raw events reported by a single Player session, then
  broadcasts them on `"engagement:<cohort_id>:<block_id>"` - one message per
  block in the batch, carrying that block's events - so that any live
  `BlockStats` process and any open teacher dashboard pick them up
  incrementally.
  """
  @spec record_events(binary(), binary() | nil, binary(), [map()]) ::
          {:ok, non_neg_integer()} | {:error, :empty}
  def record_events(account_id, cohort_id, session_id, events) do
    case Events.record_events(account_id, cohort_id, session_id, events) do
      {:ok, {count, rows}} ->
        notify_engagement_subscribers(rows)
        {:ok, count}

      {:error, :empty} = error ->
        error
    end
  end

  @doc """
  Drops events belonging to `:survey` blocks.

  A survey collects no telemetry. That is not a preference: engagement events
  are account-keyed and timestamped, so `engagement_events(account_id,
  block_id, occurred_at)` would say exactly who was looking at a feedback
  question and when - which is worth more to a curious instructor than the
  survey's own privacy rules are worth to a student, and would quietly undo
  them.

  The client is kept from reporting these in the first place (the player
  omits `data-block-id` on a survey block, and the tracker skips nodes marked
  `data-engagement="off"`), but a client is a client. This is the
  authoritative check, and it lives here - rather than inline in the player -
  because `Player`, `Exam` and `TicketExam` each have their own copy of the
  batch handler and the rule must not survive in only two of them.
  """
  @spec reject_survey_events([map()], MapSet.t()) :: [map()]
  def reject_survey_events(events, survey_block_ids) do
    if MapSet.size(survey_block_ids) == 0 do
      events
    else
      Enum.reject(events, &MapSet.member?(survey_block_ids, &1[:block_id] || &1["block_id"]))
    end
  end

  defdelegate list_events_for_scope(block_ids, cohort_id \\ nil), to: Events

  @doc """
  Schedules the deletion of a student's (`:account`) or a cohort's
  (`:cohort`) raw engagement events, keeping the aggregates computed from
  them. Requires `engagement.delete`. See `Athena.Engagement.Purges`.
  """
  defdelegate purge_raw_events(user, scope, scope_id), to: Purges, as: :request
  defdelegate normalize_event(raw_event, section_id), to: Events
  defdelegate normalize_exam_event(raw_event, section_id, submission_id), to: Events

  defdelegate normalize_proctoring_layout(samples),
    to: Athena.Engagement.Layout,
    as: :sanitize_samples

  @doc "The event types the proctoring monitor actually accumulates - used to decide whether a server-originated event is even worth forwarding."
  defdelegate proctoring_tracked_event_types(), to: ProctoringMonitor, as: :tracked_event_types

  @doc "Fire-and-forget: accumulates a batch of already-normalized events for one exam attempt."
  defdelegate report_proctoring_events(submission_id, cohort_id, block_id, events),
    to: ProctoringMonitor,
    as: :report_events

  @doc """
  Liveness ping for one exam attempt - see `ProctoringMonitor.heartbeat/4`.
  `layout_samples` are the window-geometry samples that rode on the ping.
  """
  def report_proctoring_heartbeat(submission_id, cohort_id, block_id, layout_samples \\ []),
    do: ProctoringMonitor.heartbeat(submission_id, cohort_id, block_id, layout_samples)

  @doc "Reports whether an exam tab is connected - see `ProctoringMonitor.connection/4`."
  defdelegate report_proctoring_connection(submission_id, cohort_id, block_id, connected?),
    to: ProctoringMonitor,
    as: :connection

  @doc """
  Live (non-destructive) risk evaluation for an in-progress exam attempt -
  what the group-monitoring view and a single submission's badge both read
  while the student is still taking the exam. Read-only; see
  `exam_proctoring_result/3` for the version called when the attempt ends.
  """
  @spec evaluate_live_proctoring(binary(), binary() | nil, binary()) :: map()
  def evaluate_live_proctoring(submission_id, cohort_id, block_id) do
    submission_id
    |> ProctoringMonitor.snapshot()
    |> Proctoring.evaluate(cohort_id, block_id, submission_id: submission_id)
  end

  @doc """
  Builds the proctoring fields to persist with the exam. Once the write
  commits, call `close_exam_proctoring/1` to stop collecting signals.
  """
  @spec exam_proctoring_result(binary(), binary() | nil, binary()) :: map()
  def exam_proctoring_result(submission_id, cohort_id, block_id) do
    {monitor_node, reading} = ProctoringMonitor.final_snapshot_with_node(submission_id)
    fields = evaluate_on_monitor_node(monitor_node, reading, cohort_id, block_id, submission_id)

    Map.put(fields, "proctoring_finished_at", DateTime.to_iso8601(DateTime.utc_now()))
  end

  defp evaluate_on_monitor_node(monitor_node, reading, cohort_id, block_id, submission_id)
       when monitor_node == node() do
    Proctoring.evaluate(reading, cohort_id, block_id, submission_id: submission_id)
  end

  # The cohort baseline is kept on the node that collected the live signals.
  defp evaluate_on_monitor_node(monitor_node, reading, cohort_id, block_id, submission_id) do
    :erpc.call(
      monitor_node,
      Proctoring,
      :evaluate,
      [reading, cohort_id, block_id, [submission_id: submission_id]],
      1_000
    )
  catch
    :error, {:erpc, _} ->
      Proctoring.evaluate(reading, cohort_id, block_id, submission_id: submission_id)
  end

  defdelegate close_exam_proctoring(submission_id), to: ProctoringMonitor, as: :close

  @doc "Risk-level summary of a submission's proctoring data, or `nil` if it has none."
  defdelegate proctoring_summary(content), to: Proctoring, as: :summary

  @doc "Full per-event breakdown of a submission's proctoring data, or `nil` if it has none."
  defdelegate proctoring_detail(content), to: Proctoring, as: :detail

  @doc "Chronological account of what happened during an exam attempt - see `ProctoringTimeline`."
  defdelegate proctoring_timeline(submission),
    to: Athena.Engagement.ProctoringTimeline,
    as: :build

  @doc "The config thresholds `Proctoring` uses, for display in the methodology modal."
  defdelegate proctoring_thresholds(), to: Proctoring, as: :thresholds

  defdelegate get_metrics(scope), to: Metrics
  defdelegate funnel(block_id, cohort_id \\ nil), to: Metrics
  defdelegate correlate(measurements_a, measurements_b), to: Metrics
  defdelegate time_series(block_id, cohort_id, metric), to: Metrics
  defdelegate flag_concerns(metrics), to: Metrics
  defdelegate student_radar(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate cohort_flag_profile(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate radar_axes(), to: Metrics
  defdelegate section_flag_totals(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate activity_heatmap(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate course_funnel(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate active_students_trend(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate nudge_correction_rate(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate course_overview(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate window_start(days), to: Metrics
  defdelegate course_map(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate cohort_summary(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate rank_course_map(entries, limit), to: Athena.Engagement.CourseMap, as: :rank
  defdelegate gradebook_engagement(cohort_id, course_id, opts \\ []), to: Metrics
  defdelegate assessment_levels(), to: Athena.Engagement.StudentAssessment, as: :levels
  defdelegate histogram(cohort_id, block_id), to: BlockStats

  @nudge_percentile_floor 10.0

  @doc """
  The percentile-rank cutoff `evaluate_nudge/5` nudges below (once a
  block/cohort pair has enough samples) - exposed so a chart can draw the
  exact line the algorithm itself decides against, instead of a teacher
  having to take the threshold on faith.
  """
  @spec nudge_percentile_floor() :: float()
  def nudge_percentile_floor, do: @nudge_percentile_floor

  @doc """
  Decides whether a student should be nudged for having dwelled on a block
  for `elapsed_seconds` - called from the Player right after a
  `viewport_exit` is recorded, using data already loaded by the caller
  (`resolved_rule` from `Athena.Content.Policy.resolve_engagement_rule/2`,
  `nudges_enabled` from the student's `Cohort`), so this never itself issues
  a database query.

  Two-tier decision, matching the "analysis methods" section of the plan:
  once a block/cohort pair has accumulated at least
  `min_sample_size_for_percentile` dwell samples (config), the decision is
  relative to the cohort's own distribution (below the 10th percentile -
  read comparable to a "guessed" pace, not a difficulty-invariant fixed
  number). Below that sample size there isn't yet a meaningful distribution
  to compare against, so it falls back to the block's configured absolute
  floor (`expected_seconds * fast_ratio_threshold`) if one is set; with
  neither enough data nor a configured floor, it does not nudge - guessing
  blindly would be worse than staying silent.
  """
  @spec evaluate_nudge(binary() | nil, binary(), map(), number(), boolean()) :: :nudge | :ok
  def evaluate_nudge(_cohort_id, _block_id, _resolved_rule, _elapsed_seconds, false), do: :ok

  def evaluate_nudge(_cohort_id, _block_id, %{nudge_enabled: false}, _elapsed_seconds, true),
    do: :ok

  def evaluate_nudge(cohort_id, block_id, resolved_rule, elapsed_seconds, true) do
    min_sample_size = Keyword.get(engagement_config(), :min_sample_size_for_percentile, 15)
    snapshot = BlockStats.snapshot(cohort_id, block_id)

    cond do
      snapshot.n >= min_sample_size ->
        case BlockStats.percentile_rank(cohort_id, block_id, elapsed_seconds) do
          percentile when is_number(percentile) and percentile <= @nudge_percentile_floor ->
            :nudge

          _ ->
            :ok
        end

      is_number(resolved_rule[:expected_seconds]) and
          is_number(resolved_rule[:fast_ratio_threshold]) ->
        floor = resolved_rule.expected_seconds * resolved_rule.fast_ratio_threshold
        if elapsed_seconds < floor, do: :nudge, else: :ok

      true ->
        :ok
    end
  end

  defp engagement_config, do: Application.get_env(:athena, Athena.Engagement, [])

  @doc false
  defp notify_engagement_subscribers(rows) do
    rows
    |> Enum.group_by(&{&1.cohort_id, &1.block_id})
    |> Enum.each(fn {{cohort_id, block_id}, block_rows} ->
      events =
        Enum.map(block_rows, fn row ->
          %{
            block_id: row.block_id,
            section_id: row.section_id,
            account_id: row.account_id,
            cohort_id: row.cohort_id,
            session_id: row.session_id,
            event_type: row.event_type,
            payload: row.payload,
            occurred_at: row.occurred_at
          }
        end)

      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "engagement:#{cohort_id}:#{block_id}",
        {:engagement_events, events}
      )
    end)
  end
end
