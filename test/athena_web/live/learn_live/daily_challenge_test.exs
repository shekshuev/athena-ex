defmodule AthenaWeb.LearnLive.DailyChallengeTest do
  use AthenaWeb.ConnCase, async: true
  use Oban.Testing, repo: Athena.Repo
  import Phoenix.LiveViewTest
  import Athena.Factory

  alias Athena.Gamification.DailyChallenges
  alias Athena.Learning.{BlockProgress, Progress}
  alias Athena.Repo

  setup %{conn: conn} do
    user = insert(:account)
    conn = init_test_session(conn, %{"account_id" => user.id})

    # `Execution.runner_available?/1` and `pick_runner/1` already find a
    # working runner without any of this: the test env's `server_role` is
    # "all" (config/test.exs), so `Athena.Execution.TaskSupervisor` starts
    # and registers itself for every language family at application boot,
    # for the whole suite's lifetime. Registering a second, test-scoped
    # runner here used to be actively harmful once a test let code execution
    # run for real: `:pg.get_members/2` returns members in no particular
    # order, so a *different*, concurrently-running test could randomly pick
    # this test's runner via `Enum.random/1` - and since that runner was
    # only ever meant to live as long as this one test, it (and any task
    # still running under it) died the moment this test exited.

    %{conn: conn, user: user}
  end

  defp enroll_and_complete(user, block) do
    insert(:enrollment, account_id: user.id, course_id: block.section.course_id)
    Progress.mark_completed(user.id, block.id)
  end

  describe "mount" do
    test "shows an empty state when there is no challenge today", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/daily-challenge")

      assert html =~ "No challenge available yet"
    end

    test "shows a solved state when today's challenge is already completed", %{
      conn: conn,
      user: user
    } do
      section = insert(:section)
      block = insert(:block, section: section, type: :code)
      enroll_and_complete(user, block)

      challenge = DailyChallenges.today_for(user.id)

      DailyChallenges.handle_block_completed(%{
        account_id: user.id,
        block_id: challenge.block_id,
        block_type: :code,
        cohort_id: nil
      })

      {:ok, _lv, html} = live(conn, ~p"/daily-challenge")

      assert html =~ "Solved today!"
    end

    test "renders the block for an active code challenge", %{conn: conn, user: user} do
      section = insert(:section)
      block = insert(:block, section: section, type: :code, content: %{"language" => "python3"})
      enroll_and_complete(user, block)

      {:ok, _lv, html} = live(conn, ~p"/daily-challenge")

      assert html =~ "daily-challenge-code-#{block.id}"
    end

    test "renders the block for an active quiz_question challenge", %{conn: conn, user: user} do
      section = insert(:section)

      block =
        insert(:block,
          section: section,
          type: :quiz_question,
          content: %{"question_type" => "exact_match", "correct_answer" => "42"}
        )

      enroll_and_complete(user, block)

      {:ok, _lv, html} = live(conn, ~p"/daily-challenge")

      assert html =~ "daily-challenge-quiz-#{block.id}"
    end

    test "never shows the account's original submission for this block", %{
      conn: conn,
      user: user
    } do
      section = insert(:section)
      block = insert(:block, section: section, type: :code, content: %{"language" => "python3"})
      enroll_and_complete(user, block)

      insert(:submission,
        account_id: user.id,
        block_id: block.id,
        status: :accepted,
        score: 100,
        content: %{"code" => "print('original solution')"}
      )

      {:ok, _lv, html} = live(conn, ~p"/daily-challenge")

      refute html =~ "Resubmit"
      refute html =~ "original solution"
      assert html =~ "Submit"
    end
  end

  describe "solving the challenge" do
    test "runs and submits SQL again after the regular attempt has passed", %{
      conn: conn,
      user: user
    } do
      section = insert(:section)

      block =
        insert(:block,
          section: section,
          type: :code,
          content: %{
            "language" => "sql",
            "time_limit" => 2.0,
            "evaluation_mode" => "query_result",
            "solution_code" => "SELECT 42 AS answer"
          }
        )

      enroll_and_complete(user, block)

      original =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :graded,
          score: 100
        )

      Phoenix.PubSub.subscribe(Athena.PubSub, "learning_events")
      {:ok, lv, _html} = live(conn, ~p"/daily-challenge")
      form_id = "#daily-challenge-code-#{block.id}"
      answer = %{"code" => "SELECT 42 AS answer"}

      assert has_element?(lv, form_id <> " button[type=submit][name=action][value=run]")
      lv |> form(form_id) |> render_submit(%{"action" => "run", "answer" => answer})

      assert [run_job] = all_enqueued(worker: Athena.Execution.TestWorker)
      assert :ok = perform_job(Athena.Execution.TestWorker, run_job.args)
      assert has_element?(lv, ".badge-success", "Accepted")
      assert has_element?(lv, form_id)
      refute_enqueued(worker: Athena.Execution.Worker)

      lv |> form(form_id) |> render_submit(%{"answer" => answer})
      assert [submit_job] = all_enqueued(worker: Athena.Execution.Worker)
      assert :ok = perform_job(Athena.Execution.Worker, submit_job.args)
      assert render(lv) =~ "Solved today!"

      assert_receive {:block_completed, %{origin: :daily_challenge} = payload}
      assert :ok = DailyChallenges.handle_block_completed(payload)
      assert DailyChallenges.today_for(user.id).completed_at
      assert Repo.reload!(original).origin == :regular

      assert Repo.get!(Athena.Learning.Submission, submit_job.args["submission_id"]).origin ==
               :daily_challenge
    end

    test "a quiz_question answered correctly marks the block completed", %{
      conn: conn,
      user: user
    } do
      section = insert(:section)

      block =
        insert(:block,
          section: section,
          type: :quiz_question,
          content: %{"question_type" => "exact_match", "correct_answer" => "42"}
        )

      enroll_and_complete(user, block)

      {:ok, lv, _html} = live(conn, ~p"/daily-challenge")

      lv
      |> form("#daily-challenge-quiz-#{block.id}", %{"answer" => "42"})
      |> render_submit()

      assert render(lv) =~ "Solved today!"

      assert Repo.get_by(BlockProgress,
               account_id: user.id,
               block_id: block.id,
               status: :completed
             )
    end

    test "a quiz_question answered incorrectly does not complete it", %{conn: conn, user: user} do
      section = insert(:section)

      block =
        insert(:block,
          section: section,
          type: :quiz_question,
          content: %{"question_type" => "exact_match", "correct_answer" => "42"}
        )

      enroll_and_complete(user, block)

      {:ok, lv, _html} = live(conn, ~p"/daily-challenge")

      html =
        lv
        |> form("#daily-challenge-quiz-#{block.id}", %{"answer" => "wrong"})
        |> render_submit()

      refute html =~ "Solved today!"
      assert html =~ "Incorrect"
    end
  end
end
