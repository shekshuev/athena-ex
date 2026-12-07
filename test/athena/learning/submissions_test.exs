defmodule Athena.Learning.SubmissionsTest do
  use Athena.DataCase, async: true

  alias Athena.Content.ScoringRules
  alias Athena.Learning.{Submissions, Submission, DraftCache}
  alias Athena.Learning.Workers.FinalizeExam
  import Athena.Factory
  import Ecto.Query

  describe "list_submissions/2" do
    setup do
      admin_role = insert(:role, permissions: ["grading.read"])
      admin = insert(:account, role: admin_role)
      %{admin: admin}
    end

    test "returns paginated submissions with default sorting (inserted_at desc)", %{admin: admin} do
      sub1 = insert(:submission, inserted_at: ~U[2026-01-01 10:00:00Z])
      sub2 = insert(:submission, inserted_at: ~U[2026-01-02 10:00:00Z])

      assert {:ok, {submissions, meta}} = Submissions.list_submissions(admin, %{})

      assert length(submissions) == 2
      assert Enum.at(submissions, 0).id == sub2.id
      assert Enum.at(submissions, 1).id == sub1.id
      assert meta.total_count == 2
    end

    test "omits content from the list but loads it for an individual submission", %{admin: admin} do
      content = %{"code" => "SELECT 1", "execution_results" => [%{"stdout" => "large result"}]}
      submission = insert(:submission, content: content, status: :graded, score: 100)

      assert {:ok, {[listed], meta}} = Submissions.list_submissions(admin, %{})

      assert listed.id == submission.id
      assert listed.account_id == submission.account_id
      assert listed.block_id == submission.block_id
      assert listed.status == :graded
      assert listed.score == 100
      assert listed.inserted_at == submission.inserted_at
      assert listed.content == %{}
      assert meta.total_count == 1
      assert Submissions.get_submission!(admin, submission.id).content == content
    end

    test "filters submissions by status", %{admin: admin} do
      insert(:submission, status: :graded)
      insert(:submission, status: :graded)
      sub_review = insert(:submission, status: :needs_review)

      params = %{
        "filters" => [
          %{"field" => "status", "op" => "==", "value" => "needs_review"}
        ]
      }

      assert {:ok, {submissions, meta}} = Submissions.list_submissions(admin, params)

      assert length(submissions) == 1
      assert hd(submissions).id == sub_review.id
      assert meta.total_count == 1
    end

    test "sorts submissions by score", %{admin: admin} do
      sub1 = insert(:submission, score: 100)
      sub2 = insert(:submission, score: 10)

      params = %{
        "order_by" => ["score"],
        "order_directions" => ["asc"]
      }

      assert {:ok, {submissions, _meta}} = Submissions.list_submissions(admin, params)

      assert Enum.map(submissions, & &1.id) == [sub2.id, sub1.id]
    end

    test "hides daily-challenge submissions by default", %{admin: admin} do
      regular = insert(:submission, origin: :regular)
      insert(:submission, origin: :daily_challenge)

      assert {:ok, {submissions, meta}} = Submissions.list_submissions(admin, %{})

      assert [%{id: id}] = submissions
      assert id == regular.id
      assert meta.total_count == 1
    end

    test "shows daily-challenge submissions when explicitly filtered on origin", %{admin: admin} do
      insert(:submission, origin: :regular)
      daily = insert(:submission, origin: :daily_challenge)

      params = %{
        "filters" => [%{"field" => "origin", "op" => "==", "value" => "daily_challenge"}]
      }

      assert {:ok, {submissions, meta}} = Submissions.list_submissions(admin, params)

      assert [%{id: id}] = submissions
      assert id == daily.id
      assert meta.total_count == 1
    end
  end

  describe "get_submission!/2" do
    setup do
      admin_role = insert(:role, permissions: ["grading.read"])
      admin = insert(:account, role: admin_role)
      %{admin: admin}
    end

    test "returns the submission with given id", %{admin: admin} do
      submission = insert(:submission)
      assert Submissions.get_submission!(admin, submission.id).id == submission.id
    end

    test "raises Ecto.NoResultsError if submission does not exist", %{admin: admin} do
      assert_raise Ecto.NoResultsError, fn ->
        Submissions.get_submission!(admin, Ecto.UUID.generate())
      end
    end
  end

  describe "get_submission/3" do
    test "returns the latest individual submission for a given account and block (ignores team submissions)" do
      account_id = Ecto.UUID.generate()
      block_id = Ecto.UUID.generate()
      team = insert(:cohort)

      insert(:submission,
        account_id: account_id,
        block_id: block_id,
        cohort_id: team.id,
        score: 50,
        inserted_at: DateTime.utc_now()
      )

      insert(:submission,
        account_id: account_id,
        block_id: block_id,
        score: 10,
        inserted_at: DateTime.add(DateTime.utc_now(), -2, :day)
      )

      latest_individual =
        insert(:submission,
          account_id: account_id,
          block_id: block_id,
          score: 100,
          inserted_at: DateTime.utc_now()
        )

      fetched = Submissions.get_submission(account_id, block_id)

      assert fetched.id == latest_individual.id
      assert fetched.score == 100
      assert fetched.cohort_id == nil
    end

    test "returns the latest team submission when cohort_id is provided (ignores individual submissions)" do
      account_id = Ecto.UUID.generate()
      teammate_id = Ecto.UUID.generate()
      block_id = Ecto.UUID.generate()
      team = insert(:cohort)

      insert(:submission,
        account_id: account_id,
        block_id: block_id,
        score: 10,
        inserted_at: DateTime.utc_now()
      )

      team_sub =
        insert(:submission,
          account_id: teammate_id,
          block_id: block_id,
          cohort_id: team.id,
          score: 85,
          inserted_at: DateTime.utc_now()
        )

      fetched = Submissions.get_submission(account_id, block_id, team.id)

      assert fetched.id == team_sub.id
      assert fetched.score == 85
      assert fetched.cohort_id == team.id
    end

    test "returns nil if no submission exists" do
      assert nil == Submissions.get_submission(Ecto.UUID.generate(), Ecto.UUID.generate())
    end
  end

  describe "get_feedback_map/3" do
    test "describes the same attempt whose score the player shows" do
      account_id = Ecto.UUID.generate()
      block_id = Ecto.UUID.generate()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      # Submission time, not score or review time, selects both code and feedback.
      insert(:submission,
        account_id: account_id,
        block_id: block_id,
        score: 80,
        status: :graded,
        feedback: "Good, but check your units",
        inserted_at: DateTime.add(now, -1, :day),
        updated_at: now
      )

      insert(:submission,
        account_id: account_id,
        block_id: block_id,
        score: 40,
        status: :graded,
        feedback: "This retry is weaker",
        inserted_at: now,
        updated_at: now
      )

      result = Submissions.get_feedback_map(account_id, [block_id])

      assert %{feedback: "This retry is weaker", status: :graded, questions: []} =
               result[block_id]
    end

    test "a rejection is not masked by an earlier, higher-scoring attempt" do
      account_id = Ecto.UUID.generate()
      block_id = Ecto.UUID.generate()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      insert(:submission,
        account_id: account_id,
        block_id: block_id,
        score: 90,
        status: :graded,
        inserted_at: DateTime.add(now, -1, :day)
      )

      insert(:submission,
        account_id: account_id,
        block_id: block_id,
        score: 0,
        status: :rejected,
        feedback: "Answer copied from a classmate.",
        inserted_at: now
      )

      # The verdict is what the student reads, and the score that goes
      # with it - a competition already disqualifies the team over it, so
      # hiding it would be punishing work nobody was told about.
      assert %{^block_id => %{status: :rejected, score: 0}} =
               Submissions.get_latest_submissions(account_id, [block_id])

      assert %{feedback: "Answer copied from a classmate.", status: :rejected} =
               Submissions.get_feedback_map(account_id, [block_id])[block_id]
    end

    test "a regrade that lowers the score shows the new comment with the new score" do
      account_id = Ecto.UUID.generate()
      block_id = Ecto.UUID.generate()

      submission =
        insert(:submission,
          account_id: account_id,
          block_id: block_id,
          score: 90,
          status: :graded
        )

      {:ok, _} =
        Submissions.system_update_submission(submission, %{
          score: 40,
          feedback: "On a second read this misses the point"
        })

      result = Submissions.get_feedback_map(account_id, [block_id])

      assert %{feedback: "On a second read this misses the point"} = result[block_id]

      assert %{^block_id => %{score: 40}} =
               Submissions.get_latest_submissions(account_id, [block_id])
    end

    test "collects per-question exam feedback ordered by question position" do
      account_id = Ecto.UUID.generate()
      exam_id = Ecto.UUID.generate()
      q1 = Ecto.UUID.generate()
      q2 = Ecto.UUID.generate()

      parent =
        insert(:submission,
          account_id: account_id,
          block_id: exam_id,
          status: :graded,
          content: %{"questions" => [%{"id" => q1}, %{"id" => q2}]}
        )

      insert(:submission,
        account_id: account_id,
        block_id: q2,
        parent_submission_id: parent.id,
        score: 50,
        feedback: "Half right"
      )

      insert(:submission,
        account_id: account_id,
        block_id: q1,
        parent_submission_id: parent.id,
        score: 100
      )

      result = Submissions.get_feedback_map(account_id, [exam_id])

      # Every question of a finished attempt, in the order the student saw
      # them - a question the instructor only rescored carries no comment
      # of its own, and used to be invisible because of it.
      assert %{
               feedback: nil,
               questions: [
                 %{number: 1, feedback: nil, score: 100},
                 %{number: 2, feedback: "Half right", score: 50}
               ]
             } = result[exam_id]

      refute Map.has_key?(result, q1)
    end

    test "an exam still in progress reports no breakdown" do
      account_id = Ecto.UUID.generate()
      exam_id = Ecto.UUID.generate()
      q1 = Ecto.UUID.generate()

      parent =
        insert(:submission,
          account_id: account_id,
          block_id: exam_id,
          status: :pending,
          content: %{"questions" => [%{"id" => q1}]}
        )

      insert(:submission,
        account_id: account_id,
        block_id: q1,
        parent_submission_id: parent.id,
        status: :pending
      )

      assert Submissions.get_feedback_map(account_id, [exam_id]) == %{}
    end

    test "omits blocks without feedback and other students' feedback" do
      account_id = Ecto.UUID.generate()
      block_id = Ecto.UUID.generate()

      insert(:submission, account_id: account_id, block_id: block_id, status: :graded)

      insert(:submission,
        account_id: Ecto.UUID.generate(),
        block_id: block_id,
        feedback: "Not yours"
      )

      assert Submissions.get_feedback_map(account_id, [block_id]) == %{}
    end
  end

  describe "get_latest_submissions/3" do
    test "returns the latest individual submissions regardless of score" do
      account_id = Ecto.UUID.generate()
      other_account_id = Ecto.UUID.generate()
      _team = insert(:cohort)

      block_1_id = Ecto.UUID.generate()
      block_2_id = Ecto.UUID.generate()
      block_3_id = Ecto.UUID.generate()

      now = DateTime.utc_now() |> DateTime.truncate(:second)
      yesterday = DateTime.add(now, -1, :day)

      _earlier_b1 =
        insert(:submission,
          account_id: account_id,
          block_id: block_1_id,
          score: 100,
          inserted_at: yesterday
        )

      latest_b1 =
        insert(:submission,
          account_id: account_id,
          block_id: block_1_id,
          score: 0,
          inserted_at: now
        )

      best_b2 =
        insert(:submission,
          account_id: account_id,
          block_id: block_2_id,
          score: 80,
          inserted_at: yesterday
        )

      insert(:submission,
        account_id: other_account_id,
        block_id: block_1_id,
        score: 99,
        inserted_at: now
      )

      block_ids = [block_1_id, block_2_id, block_3_id]
      result = Submissions.get_latest_submissions(account_id, block_ids)

      assert map_size(result) == 2

      assert result[block_1_id].id == latest_b1.id
      assert result[block_1_id].score == 0

      assert result[block_2_id].id == best_b2.id
      assert result[block_2_id].score == 80

      refute Map.has_key?(result, block_3_id)
    end

    test "returns a map of the latest team submissions for the given block ids" do
      account_id = Ecto.UUID.generate()
      teammate_id = Ecto.UUID.generate()
      team = insert(:cohort)

      block_1_id = Ecto.UUID.generate()

      insert(:submission,
        account_id: account_id,
        block_id: block_1_id,
        score: 10,
        inserted_at: DateTime.utc_now()
      )

      team_sub =
        insert(:submission,
          account_id: teammate_id,
          block_id: block_1_id,
          cohort_id: team.id,
          score: 100,
          inserted_at: DateTime.utc_now()
        )

      result = Submissions.get_latest_submissions(account_id, [block_1_id], team.id)

      assert map_size(result) == 1
      assert result[block_1_id].id == team_sub.id
      assert result[block_1_id].cohort_id == team.id
    end

    test "returns an empty map if no submissions exist for the given blocks" do
      account_id = Ecto.UUID.generate()
      block_ids = [Ecto.UUID.generate(), Ecto.UUID.generate()]

      assert %{} == Submissions.get_latest_submissions(account_id, block_ids)
    end
  end

  describe "create_submission/2" do
    test "creates an individual submission, forcing account_id to prevent spoofing" do
      user = insert(:account)
      block = insert(:block)

      attrs = %{
        "account_id" => Ecto.UUID.generate(),
        "block_id" => block.id,
        "content" => %{"flag" => "athena{1337}"},
        "status" => "pending"
      }

      assert {:ok, %Submission{} = submission} = Submissions.create_submission(user, attrs)

      assert submission.account_id == user.id
      assert submission.block_id == block.id
    end

    test "creates a team submission when cohort_id is provided" do
      user = insert(:account)
      block = insert(:block)
      cohort = insert(:cohort, type: :team)

      attrs = %{
        "block_id" => block.id,
        "cohort_id" => cohort.id,
        "content" => %{"flag" => "team_flag{999}"},
        "status" => "pending"
      }

      assert {:ok, %Submission{} = submission} = Submissions.create_submission(user, attrs)
      assert submission.account_id == user.id
      assert submission.cohort_id == cohort.id
    end

    test "returns error changeset with missing required attributes" do
      user = insert(:account)
      assert {:error, changeset} = Submissions.create_submission(user, %{})
      assert "can't be blank" in errors_on(changeset).block_id
    end
  end

  describe "update_submission/3 and system_update_submission/2" do
    setup do
      admin_role = insert(:role, permissions: ["grading.update"])
      admin = insert(:account, role: admin_role)
      student = insert(:account, role: insert(:role, permissions: []))

      %{admin: admin, student: student}
    end

    test "system_update_submission/2 updates attributes without ACL (for Evaluator)" do
      submission = insert(:submission, status: :pending, score: 0)

      assert {:ok, updated} = Submissions.system_update_submission(submission, %{"score" => 100})
      assert updated.score == 100
    end

    test "update_submission/3 works if user has global grading.update permission", %{admin: admin} do
      submission = insert(:submission, status: :pending, score: 0)

      assert {:ok, updated} =
               Submissions.update_submission(admin, submission, %{
                 "feedback" => "Good job!",
                 "score" => 100,
                 "status" => "graded"
               })

      assert updated.score == 100
      assert updated.status == :graded
      assert updated.feedback == "Good job!"
    end

    test "update_submission/3 returns forbidden if user lacks permission", %{student: student} do
      submission = insert(:submission)

      assert {:error, :forbidden} =
               Submissions.update_submission(student, submission, %{"score" => 100})
    end
  end

  describe "ACL: own_only policy for update_submission/3" do
    setup do
      role =
        insert(:role,
          permissions: ["grading.update", "courses.read"],
          policies: %{
            "grading.update" => ["own_only"],
            "courses.read" => ["own_only"]
          }
        )

      instructor = insert(:account, role: role)
      student = insert(:account, role: insert(:role, permissions: []))

      %{instructor: instructor, student: student}
    end

    test "allows update if instructor owns the course", %{
      instructor: instructor,
      student: student
    } do
      course = insert(:course, owner_id: instructor.id)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      submission = insert(:submission, account_id: student.id, block_id: block.id, score: 0)

      assert {:ok, updated} =
               Submissions.update_submission(instructor, submission, %{"score" => 100})

      assert updated.score == 100
    end

    test "returns forbidden if instructor does NOT own the course", %{
      instructor: instructor,
      student: student
    } do
      other_admin = insert(:account)
      course = insert(:course, owner_id: other_admin.id)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      submission = insert(:submission, account_id: student.id, block_id: block.id, score: 0)

      assert {:error, :forbidden} =
               Submissions.update_submission(instructor, submission, %{"score" => 100})
    end
  end

  describe "get_team_leaderboard/2 with configured scoring" do
    setup do
      course = insert(:course, type: :competition)
      section = insert(:section, course: course)

      teams =
        for name <- ~w(Alpha Beta Gamma) do
          team = insert(:cohort, name: name, type: :team)
          insert(:enrollment, course_id: course.id, cohort_id: team.id)
          team
        end

      %{course: course, section: section, teams: teams}
    end

    defp solve(block, team, opts \\ []) do
      insert(
        :submission,
        Keyword.merge(
          [
            block_id: block.id,
            cohort_id: team.id,
            score: 100,
            status: :graded,
            inserted_at: ~U[2026-01-01 10:00:00Z]
          ],
          opts
        )
      )
    end

    defp score_for(board, team), do: Enum.find(board, &(&1.team_id == team.id)).total_score

    test "nil scoring is byte-for-byte the static default", ctx do
      [alpha | _] = ctx.teams
      block = insert(:block, section: ctx.section)
      solve(block, alpha, score: 73)

      assert Submissions.get_team_leaderboard(ctx.course.id, nil) ==
               Submissions.get_team_leaderboard(ctx.course.id, %ScoringRules{})
    end

    test "a task gets cheaper the more teams solve it", ctx do
      [alpha, beta, gamma] = ctx.teams
      block = insert(:block, section: ctx.section)

      rules = %ScoringRules{mode: :dynamic, initial: 500, minimum: 100, decay: 20}

      solve(block, alpha)
      assert score_for(Submissions.get_team_leaderboard(ctx.course.id, rules), alpha) == 500

      solve(block, beta)
      board = Submissions.get_team_leaderboard(ctx.course.id, rules)

      # Everyone's share falls together - including the team that got
      # there first.
      assert score_for(board, alpha) == 480
      assert score_for(board, beta) == 480

      solve(block, gamma)
      assert score_for(Submissions.get_team_leaderboard(ctx.course.id, rules), alpha) == 460
    end

    test "a block's own weight is what it decays from", ctx do
      [alpha, beta, _] = ctx.teams
      block = insert(:block, section: ctx.section, points: 300)

      rules = %ScoringRules{mode: :dynamic, initial: 500, minimum: 100, decay: 20}

      solve(block, alpha)
      solve(block, beta)

      assert score_for(Submissions.get_team_leaderboard(ctx.course.id, rules), alpha) == 280
    end

    test "static mode respects a block's weight too", ctx do
      [alpha | _] = ctx.teams
      block = insert(:block, section: ctx.section, points: 300)

      solve(block, alpha, score: 60)

      assert score_for(Submissions.get_team_leaderboard(ctx.course.id, %ScoringRules{}), alpha) ==
               180
    end

    test "an incomplete attempt does not make the task cheaper for anyone", ctx do
      [alpha, beta, _] = ctx.teams
      block = insert(:block, section: ctx.section)

      rules = %ScoringRules{mode: :dynamic, initial: 500, minimum: 100, decay: 20}

      solve(block, alpha)
      solve(block, beta, score: 99)

      board = Submissions.get_team_leaderboard(ctx.course.id, rules)

      assert score_for(board, alpha) == 500
      assert score_for(board, beta) == 495
    end

    test "tiebreakers are applied in the author's order", ctx do
      [alpha, beta, _] = ctx.teams
      block = insert(:block, section: ctx.section)

      # Alpha solved later but in one attempt; Beta solved earlier after
      # three.
      solve(block, alpha, inserted_at: ~U[2026-01-02 10:00:00Z])

      solve(block, beta, inserted_at: ~U[2026-01-01 10:00:00Z])
      solve(block, beta, score: 0, inserted_at: ~U[2026-01-01 09:00:00Z])
      solve(block, beta, score: 0, inserted_at: ~U[2026-01-01 08:00:00Z])

      by_time = %ScoringRules{tiebreakers: [:time, :attempts]}
      by_attempts = %ScoringRules{tiebreakers: [:attempts, :time]}

      assert [%{team_name: "Beta"}, %{team_name: "Alpha"} | _] =
               Submissions.get_team_leaderboard(ctx.course.id, by_time)

      assert [%{team_name: "Alpha"}, %{team_name: "Beta"} | _] =
               Submissions.get_team_leaderboard(ctx.course.id, by_attempts)
    end

    test "first blood ranks a team above an equal total", ctx do
      [alpha, beta, _] = ctx.teams
      block1 = insert(:block, section: ctx.section)
      block2 = insert(:block, section: ctx.section)

      solve(block1, alpha, inserted_at: ~U[2026-01-01 08:00:00Z])
      solve(block2, alpha, inserted_at: ~U[2026-01-01 09:00:00Z])

      solve(block1, beta, inserted_at: ~U[2026-01-02 10:00:00Z])
      solve(block2, beta, inserted_at: ~U[2026-01-02 11:00:00Z])

      rules = %ScoringRules{tiebreakers: [:first_blood]}

      assert [%{team_name: "Alpha", first_bloods: 2}, %{team_name: "Beta"} | _] =
               Submissions.get_team_leaderboard(ctx.course.id, rules)
    end

    test "disqualification can be turned off", ctx do
      [alpha, beta, _] = ctx.teams
      block = insert(:block, section: ctx.section)

      solve(block, alpha, score: 50)
      solve(block, beta, score: 0, status: :rejected, inserted_at: ~U[2026-01-01 10:00:00Z])
      solve(block, beta, score: 90, inserted_at: ~U[2026-01-02 10:00:00Z])

      strict = Submissions.get_team_leaderboard(ctx.course.id, %ScoringRules{})

      lenient =
        Submissions.get_team_leaderboard(
          ctx.course.id,
          %ScoringRules{disqualify_on_rejected: false}
        )

      assert [%{team_name: "Alpha"} | _] = strict
      assert Enum.find(strict, &(&1.team_name == "Beta")).is_disqualified

      assert [%{team_name: "Beta", is_disqualified: false} | _] = lenient
    end

    test "a team that has never submitted sorts last, not first", ctx do
      [alpha, _beta, _gamma] = ctx.teams
      block = insert(:block, section: ctx.section)

      solve(block, alpha, score: 0)

      board = Submissions.get_team_leaderboard(ctx.course.id, %ScoringRules{})

      assert [%{team_name: "Alpha"} | rest] = board
      assert Enum.all?(rest, &is_nil(&1.last_activity))
    end

    test "the latest unscored attempt does not fall back to an older grade", ctx do
      [alpha | _] = ctx.teams
      block = insert(:block, section: ctx.section)

      solve(block, alpha, score: 90, inserted_at: ~U[2026-01-01 10:00:00Z])

      unscored = solve(block, alpha, status: :needs_review, inserted_at: ~U[2026-01-02 10:00:00Z])

      {1, _} =
        Submission |> where([s], s.id == ^unscored.id) |> Repo.update_all(set: [score: nil])

      assert score_for(Submissions.get_team_leaderboard(ctx.course.id, %ScoringRules{}), alpha) ==
               0
    end
  end

  describe "get_team_leaderboard/1" do
    test "calculates team scores from latest attempts and handles ties by time" do
      course = insert(:course)
      section = insert(:section, course: course)
      block1 = insert(:block, section: section)
      block2 = insert(:block, section: section)

      team1 = insert(:cohort, name: "Team Alpha", type: :team)
      team2 = insert(:cohort, name: "Team Beta", type: :team)
      team3 = insert(:cohort, name: "Team Gamma", type: :team)

      insert(:enrollment, course_id: course.id, cohort_id: team1.id)
      insert(:enrollment, course_id: course.id, cohort_id: team2.id)
      insert(:enrollment, course_id: course.id, cohort_id: team3.id)

      insert(:submission,
        block_id: block1.id,
        cohort_id: team1.id,
        score: 50,
        status: :graded,
        inserted_at: ~U[2026-01-01 09:00:00Z]
      )

      insert(:submission,
        block_id: block1.id,
        cohort_id: team1.id,
        score: 100,
        status: :graded,
        inserted_at: ~U[2026-01-01 10:00:00Z]
      )

      insert(:submission,
        block_id: block2.id,
        cohort_id: team1.id,
        score: 50,
        status: :graded,
        inserted_at: ~U[2026-01-01 12:00:00Z]
      )

      insert(:submission,
        block_id: block1.id,
        cohort_id: team2.id,
        score: 100,
        status: :graded,
        inserted_at: ~U[2026-01-02 10:00:00Z]
      )

      insert(:submission,
        block_id: block2.id,
        cohort_id: team2.id,
        score: 50,
        status: :graded,
        inserted_at: ~U[2026-01-02 12:00:00Z]
      )

      insert(:submission, block_id: block1.id, cohort_id: team3.id, score: 80, status: :graded)

      insert(:submission, block_id: block1.id, cohort_id: nil, score: 100, status: :graded)

      other_course_section = insert(:section)
      other_block = insert(:block, section: other_course_section)

      insert(:submission,
        block_id: other_block.id,
        cohort_id: team1.id,
        score: 100,
        status: :graded
      )

      leaderboard = Submissions.get_team_leaderboard(course.id)

      assert length(leaderboard) == 3

      [first, second, third] = leaderboard

      assert first.team_id == team1.id
      assert first.total_score == 150
      assert first.team_name == "Team Alpha"
      assert second.team_id == team2.id
      assert second.total_score == 150
      assert second.team_name == "Team Beta"
      assert third.team_id == team3.id
      assert third.total_score == 80
      assert third.team_name == "Team Gamma"
    end
  end

  describe "get_user_cohort_for_course/2" do
    test "returns the active cohort a user belongs to for a given course" do
      user = insert(:account)
      course = insert(:course)
      cohort = insert(:cohort, type: :team)

      insert(:cohort_membership, account_id: user.id, cohort_id: cohort.id)

      insert(:enrollment, course_id: course.id, cohort_id: cohort.id, status: :active)

      result = Athena.Learning.Enrollments.get_user_cohort_for_course(user.id, course.id)
      assert result.id == cohort.id
    end

    test "returns nil if user is not in any cohort for the course" do
      user = insert(:account)
      course = insert(:course)

      assert nil == Athena.Learning.Enrollments.get_user_cohort_for_course(user.id, course.id)
    end

    test "returns nil if the cohort enrollment is dropped" do
      user = insert(:account)
      course = insert(:course)
      cohort = insert(:cohort)

      insert(:cohort_membership, account_id: user.id, cohort_id: cohort.id)
      insert(:enrollment, course_id: course.id, cohort_id: cohort.id, status: :dropped)

      assert nil == Athena.Learning.Enrollments.get_user_cohort_for_course(user.id, course.id)
    end
  end

  describe "ACL: list_submissions/2 and get_submission!/2" do
    setup do
      role = insert(:role, permissions: ["grading.read"])
      instructor = insert(:account, role: role)
      student = insert(:account, role: insert(:role, permissions: []))

      %{instructor: instructor, student: student}
    end

    test "instructor with grading.read can list submissions", %{instructor: instructor} do
      insert_list(3, :submission)

      {:ok, {submissions, meta}} = Submissions.list_submissions(instructor, %{})
      assert length(submissions) == 3
      assert meta.total_count == 3
    end

    test "instructor with grading.read can get specific submission", %{instructor: instructor} do
      submission = insert(:submission)

      fetched = Submissions.get_submission!(instructor, submission.id)
      assert fetched.id == submission.id
    end

    test "student without grading.read cannot list submissions", %{student: student} do
      insert_list(3, :submission)

      {:ok, {submissions, _meta}} = Submissions.list_submissions(student, %{})
      assert submissions == []
    end

    test "student without grading.read cannot get specific submission", %{student: student} do
      submission = insert(:submission)

      assert_raise Ecto.NoResultsError, fn ->
        Submissions.get_submission!(student, submission.id)
      end
    end
  end

  describe "ACL: own_only policy for submissions" do
    setup do
      role =
        insert(:role,
          permissions: ["grading.read", "courses.read"],
          policies: %{
            "grading.read" => ["own_only"],
            "courses.read" => ["own_only"]
          }
        )

      instructor_account = insert(:account, role: role)
      student_account = insert(:account, role: insert(:role, permissions: []))

      %{instructor: instructor_account, student: student_account}
    end

    test "sees submissions for owned courses (via course ownership)", %{
      instructor: instructor,
      student: student
    } do
      course = insert(:course, owner_id: instructor.id)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      sub = insert(:submission, account_id: student.id, block_id: block.id)

      {:ok, {submissions, _meta}} = Submissions.list_submissions(instructor, %{})

      assert length(submissions) == 1
      assert hd(submissions).id == sub.id
    end

    test "sees submissions for assigned cohorts (even if course is owned by someone else)", %{
      instructor: instructor,
      student: student
    } do
      other_admin = insert(:account)

      course = insert(:course, owner_id: other_admin.id)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      cohort = insert(:cohort)
      instructor_profile = insert(:instructor, owner_id: instructor.id)
      insert(:cohort_instructor, instructor_id: instructor_profile.id, cohort_id: cohort.id)

      sub = insert(:submission, account_id: student.id, block_id: block.id, cohort_id: cohort.id)

      {:ok, {submissions, _meta}} = Submissions.list_submissions(instructor, %{})

      assert length(submissions) == 1
      assert hd(submissions).id == sub.id
    end

    test "does not see submissions for unassigned cohorts and courses", %{
      instructor: instructor,
      student: student
    } do
      other_admin = insert(:account)

      course = insert(:course, owner_id: other_admin.id)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      other_cohort = insert(:cohort)

      insert(:submission, account_id: student.id, block_id: block.id, cohort_id: other_cohort.id)
      insert(:submission, account_id: student.id, block_id: block.id, cohort_id: nil)

      {:ok, {submissions, _meta}} = Submissions.list_submissions(instructor, %{})

      assert submissions == []
    end

    test "sees their group's students' own work on the group's courses, nothing else of theirs",
         %{instructor: instructor, student: student} do
      other_admin = insert(:account)
      group_course = insert(:course, owner_id: other_admin.id)
      other_course = insert(:course, owner_id: other_admin.id)
      block = insert(:block, section: insert(:section, course: group_course))
      other_block = insert(:block, section: insert(:section, course: other_course))

      group = insert(:cohort, type: :academic, owner_id: other_admin.id)
      instructor_profile = insert(:instructor, owner_id: instructor.id)
      insert(:cohort_instructor, instructor_id: instructor_profile.id, cohort_id: group.id)
      insert(:cohort_membership, account_id: student.id, cohort_id: group.id)
      insert(:enrollment, cohort_id: group.id, course_id: group_course.id)

      someone_elses_team = insert(:cohort, type: :team, owner_id: other_admin.id)

      own = insert(:submission, account_id: student.id, block_id: block.id)
      # The same student's work on a course the group isn't taking...
      insert(:submission, account_id: student.id, block_id: other_block.id)
      # ...and their share of another teacher's team work, stay hidden.
      insert(:submission,
        account_id: student.id,
        block_id: block.id,
        cohort_id: someone_elses_team.id
      )

      {:ok, {submissions, _meta}} = Submissions.list_submissions(instructor, %{})

      assert Enum.map(submissions, & &1.id) == [own.id]
    end

    test "owning a group counts as much as being assigned to it", %{
      instructor: instructor,
      student: student
    } do
      other_admin = insert(:account)
      course = insert(:course, owner_id: other_admin.id)
      block = insert(:block, section: insert(:section, course: course))

      group = insert(:cohort, type: :academic, owner_id: instructor.id)
      insert(:cohort_membership, account_id: student.id, cohort_id: group.id)
      insert(:enrollment, cohort_id: group.id, course_id: course.id)

      own = insert(:submission, account_id: student.id, block_id: block.id)

      {:ok, {submissions, _meta}} = Submissions.list_submissions(instructor, %{})

      assert Enum.map(submissions, & &1.id) == [own.id]
    end
  end

  describe "delete_submission_with_rollback/2" do
    setup do
      admin_role = insert(:role, permissions: ["grading.update", "courses.read"])
      admin = insert(:account, role: admin_role)
      student = insert(:account, role: insert(:role, permissions: []))

      course = insert(:course)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      %{admin: admin, student: student, course: course, section: section, block: block}
    end

    test "deletes submission and rolls back progress if user has permission", %{
      admin: admin,
      student: student,
      section: section,
      block: block
    } do
      submission =
        insert(:submission, account_id: student.id, block_id: block.id, status: :pending)

      Athena.Learning.Progress.mark_completed(student.id, block.id)
      assert block.id in Athena.Learning.Progress.completed_block_ids(student.id, section.id)

      assert {:ok, deleted_sub} =
               Submissions.delete_submission_with_rollback(admin, submission)

      assert deleted_sub.id == submission.id

      assert_raise Ecto.NoResultsError, fn ->
        Submissions.get_submission!(admin, submission.id)
      end

      refute block.id in Athena.Learning.Progress.completed_block_ids(student.id, section.id)
    end

    test "returns forbidden if user lacks permission", %{
      student: student,
      block: block
    } do
      submission = insert(:submission, account_id: student.id, block_id: block.id)

      assert {:error, :forbidden} =
               Submissions.delete_submission_with_rollback(student, submission)
    end
  end

  describe "ACL: own_only policy for delete_submission_with_rollback/2" do
    setup do
      role =
        insert(:role,
          permissions: ["grading.update", "courses.read"],
          policies: %{
            "grading.update" => ["own_only"],
            "courses.read" => ["own_only"]
          }
        )

      instructor = insert(:account, role: role)
      student = insert(:account, role: insert(:role, permissions: []))

      %{instructor: instructor, student: student}
    end

    test "allows delete if instructor owns the course", %{
      instructor: instructor,
      student: student
    } do
      course = insert(:course, owner_id: instructor.id)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      submission = insert(:submission, account_id: student.id, block_id: block.id)

      assert {:ok, _deleted} =
               Submissions.delete_submission_with_rollback(instructor, submission)
    end

    test "returns forbidden if instructor does NOT own the course", %{
      instructor: instructor,
      student: student
    } do
      other_admin = insert(:account)
      course = insert(:course, owner_id: other_admin.id)
      section = insert(:section, course: course)
      block = insert(:block, section: section)

      submission = insert(:submission, account_id: student.id, block_id: block.id)

      assert {:error, :forbidden} =
               Submissions.delete_submission_with_rollback(instructor, submission)
    end
  end

  describe "save_draft/4" do
    test "creates a new draft submission in DB and caches it" do
      user = insert(:account)
      block = insert(:block)
      content = %{"type" => :quiz_question, "text_answer" => "My draft answer"}

      assert {:ok, draft} = Submissions.save_draft(user, block.id, content)

      assert draft.status == :draft
      assert draft.account_id == user.id
      assert draft.block_id == block.id
      assert draft.content["text_answer"] == "My draft answer"
      assert draft.cohort_id == nil
      assert DraftCache.get_draft(user.id, nil, block.id) == content
    end

    test "updates existing draft instead of creating a new one (upsert)" do
      user = insert(:account)
      block = insert(:block)

      {:ok, draft1} =
        Submissions.save_draft(user, block.id, %{
          "type" => :quiz_question,
          "text_answer" => "First version"
        })

      {:ok, draft2} =
        Submissions.save_draft(user, block.id, %{
          "type" => :quiz_question,
          "text_answer" => "Second version"
        })

      assert draft1.id == draft2.id
      assert draft2.content["text_answer"] == "Second version"

      drafts =
        Repo.all(
          from s in Submission,
            where: s.account_id == ^user.id and s.block_id == ^block.id and s.status == :draft
        )

      assert length(drafts) == 1
    end

    test "creates team draft when cohort_id is provided" do
      user = insert(:account)
      teammate = insert(:account)
      team = insert(:cohort, type: :team)
      block = insert(:block)
      content = %{"type" => :quiz_question, "text_answer" => "Team answer"}

      assert {:ok, draft} = Submissions.save_draft(user, block.id, content, team.id)

      assert draft.cohort_id == team.id
      assert draft.account_id == user.id
      assert draft.content["text_answer"] == "Team answer"

      assert DraftCache.get_draft(user.id, team.id, block.id) == content
      assert DraftCache.get_draft(teammate.id, team.id, block.id) == content
    end

    test "broadcasts draft update via PubSub for team submissions" do
      user = insert(:account)
      team = insert(:cohort, type: :team)
      block = insert(:block)
      content = %{"type" => :quiz_question, "text_answer" => "Live collab"}

      DraftCache.subscribe_to_draft_updates(team.id, block.id)

      {:ok, _draft} = Submissions.save_draft(user, block.id, content, team.id)

      assert_receive {:draft_updated,
                      %{block_id: block_id, content: received_content, updater_id: updater_id}}

      assert block_id == block.id
      assert received_content == content
      assert updater_id == user.id
    end

    test "does NOT broadcast for individual submissions" do
      user = insert(:account)
      block = insert(:block)
      content = %{"type" => :quiz_question, "text_answer" => "Solo work"}

      {:ok, _draft} = Submissions.save_draft(user, block.id, content)

      refute_receive {:draft_updated, _}
    end
  end

  describe "get_draft/3" do
    test "returns draft content from cache if present" do
      user = insert(:account)
      block = insert(:block)
      content = %{"type" => "quiz_question", "text_answer" => "Cached answer"}

      DraftCache.save_draft(user.id, nil, block.id, content)

      assert Submissions.get_draft(user.id, block.id) == content
    end

    test "falls back to DB and restores to cache if cache is empty" do
      user = insert(:account)
      block = insert(:block)
      content = %{"type" => "quiz_question", "text_answer" => "DB answer"}

      {:ok, _draft} = Submissions.save_draft(user, block.id, content)

      DraftCache.clear_draft(user.id, nil, block.id)

      result = Submissions.get_draft(user.id, block.id)
      assert result == content
      assert DraftCache.get_draft(user.id, nil, block.id) == content
    end

    test "returns nil if draft does not exist in cache or DB" do
      user = insert(:account)
      block = insert(:block)

      assert Submissions.get_draft(user.id, block.id) == nil
    end

    test "returns team draft when cohort_id is provided" do
      user = insert(:account)
      teammate = insert(:account)
      team = insert(:cohort, type: :team)
      block = insert(:block)
      content = %{"type" => :quiz_question, "text_answer" => "Shared team draft"}

      {:ok, _draft} = Submissions.save_draft(teammate, block.id, content, team.id)

      assert Submissions.get_draft(user.id, block.id, team.id) == content
    end

    test "does not leak individual drafts to team context" do
      user = insert(:account)
      team = insert(:cohort, type: :team)
      block = insert(:block)
      individual_content = %{"type" => :quiz_question, "text_answer" => "My private work"}
      team_content = %{"type" => :quiz_question, "text_answer" => "Team work"}

      {:ok, _} = Submissions.save_draft(user, block.id, individual_content)

      {:ok, _} = Submissions.save_draft(user, block.id, team_content, team.id)

      assert Submissions.get_draft(user.id, block.id, team.id) == team_content
      assert Submissions.get_draft(user.id, block.id) == individual_content
    end
  end

  describe "clear_draft/3" do
    test "removes draft from cache but keeps it in DB" do
      user = insert(:account)
      block = insert(:block)
      content = %{"type" => "quiz_question", "text_answer" => "To be cleared"}

      {:ok, _draft} = Submissions.save_draft(user, block.id, content)

      assert DraftCache.get_draft(user.id, nil, block.id) == content
      Submissions.clear_draft(user.id, block.id)

      assert DraftCache.get_draft(user.id, nil, block.id) == nil
      assert Submissions.get_draft(user.id, block.id) == content
    end
  end

  describe "create_submission/2 with draft upsert" do
    test "updates existing draft instead of creating new submission" do
      user = insert(:account)
      block = insert(:block)

      {:ok, draft} =
        Submissions.save_draft(user, block.id, %{
          "type" => :quiz_question,
          "text_answer" => "Draft version"
        })

      attrs = %{
        "block_id" => block.id,
        "status" => :pending,
        "content" => %{"type" => :quiz_question, "text_answer" => "Final answer"}
      }

      assert {:ok, submission} = Submissions.create_submission(user, attrs)
      assert submission.id == draft.id
      assert submission.status == :pending
      assert submission.content["text_answer"] == "Final answer"

      submissions =
        Repo.all(
          from s in Submission, where: s.account_id == ^user.id and s.block_id == ^block.id
        )

      assert length(submissions) == 1
      assert DraftCache.get_draft(user.id, nil, block.id) == nil
    end

    test "creates new submission when no draft exists" do
      user = insert(:account)
      block = insert(:block)

      attrs = %{
        "block_id" => block.id,
        "status" => :pending,
        "content" => %{"type" => :quiz_question, "text_answer" => "Fresh submission"}
      }

      assert {:ok, submission} = Submissions.create_submission(user, attrs)

      assert submission.status == :pending
      assert submission.account_id == user.id
      assert submission.block_id == block.id
    end

    test "upserts team draft correctly" do
      user = insert(:account)
      team = insert(:cohort, type: :team)
      block = insert(:block)

      {:ok, draft} =
        Submissions.save_draft(
          user,
          block.id,
          %{"type" => :quiz_question, "text_answer" => "Team draft"},
          team.id
        )

      attrs = %{
        "block_id" => block.id,
        "cohort_id" => team.id,
        "status" => :pending,
        "content" => %{"type" => :quiz_question, "text_answer" => "Final team answer"}
      }

      assert {:ok, submission} = Submissions.create_submission(user, attrs)

      assert submission.id == draft.id
      assert submission.cohort_id == team.id
      assert submission.content["text_answer"] == "Final team answer"
      assert DraftCache.get_draft(user.id, team.id, block.id) == nil
    end
  end

  describe "draft filtering in queries" do
    test "list_submissions excludes drafts from results" do
      admin_role = insert(:role, permissions: ["grading.read"])
      admin = insert(:account, role: admin_role)
      student = insert(:account)
      block = insert(:block)

      insert(:submission, account_id: student.id, block_id: block.id, status: :pending)

      Submissions.save_draft(student, block.id, %{
        "type" => :quiz_question,
        "text_answer" => "Hidden draft"
      })

      {:ok, {submissions, meta}} = Submissions.list_submissions(admin, %{})

      assert length(submissions) == 1
      assert hd(submissions).status == :pending
      assert meta.total_count == 1
    end

    test "get_submission/3 excludes drafts" do
      account_id = Ecto.UUID.generate()
      block_id = Ecto.UUID.generate()

      insert(:submission, account_id: account_id, block_id: block_id, status: :draft)

      regular_sub =
        insert(:submission, account_id: account_id, block_id: block_id, status: :pending)

      fetched = Submissions.get_submission(account_id, block_id)
      assert fetched.id == regular_sub.id
      assert fetched.status == :pending
    end

    test "get_latest_submissions/3 excludes drafts" do
      account_id = Ecto.UUID.generate()
      block_1_id = Ecto.UUID.generate()
      block_2_id = Ecto.UUID.generate()

      insert(:submission,
        account_id: account_id,
        block_id: block_1_id,
        status: :draft,
        score: 100
      )

      regular_sub =
        insert(:submission,
          account_id: account_id,
          block_id: block_2_id,
          status: :graded,
          score: 80
        )

      result = Submissions.get_latest_submissions(account_id, [block_1_id, block_2_id])

      assert map_size(result) == 1
      assert result[block_2_id].id == regular_sub.id
      refute Map.has_key?(result, block_1_id)
    end

    test "get_team_leaderboard/1 ignores draft submissions" do
      course = insert(:course)
      section = insert(:section, course: course)
      block = insert(:block, section: section)
      team = insert(:cohort, name: "Drafters", type: :team)

      insert(:enrollment, course_id: course.id, cohort_id: team.id)

      insert(:submission,
        block_id: block.id,
        cohort_id: team.id,
        score: 100,
        status: :draft
      )

      insert(:submission,
        block_id: block.id,
        cohort_id: team.id,
        score: 50,
        status: :graded
      )

      leaderboard = Submissions.get_team_leaderboard(course.id)

      assert length(leaderboard) == 1
      [team_stats] = leaderboard
      assert team_stats.total_score == 50
    end
  end

  describe "exam submissions hierarchy" do
    setup do
      account = insert(:account)
      exam_block = insert(:block, type: "quiz_exam")
      question_block = insert(:block, type: "quiz_question")

      %{
        account: account,
        exam_block: exam_block,
        question_block: question_block
      }
    end

    test "start_exam_submission creates a parent submission with expires_at", %{
      account: account,
      exam_block: exam_block
    } do
      time_limit = 3600

      {:ok, parent} =
        Submissions.start_exam_submission(account.id, exam_block.id, nil, time_limit)

      assert parent.parent_submission_id == nil
      assert parent.status == :pending
      assert parent.expires_at != nil

      expected_expires = DateTime.add(DateTime.utc_now(), time_limit, :second)
      assert DateTime.diff(parent.expires_at, expected_expires, :second) < 2

      assert_enqueued(
        worker: FinalizeExam,
        args: %{submission_id: parent.id},
        scheduled_at: parent.expires_at
      )
    end

    test "save_question_submission creates child linked to parent", %{
      account: account,
      exam_block: exam_block,
      question_block: question_block
    } do
      {:ok, parent} = Submissions.start_exam_submission(account.id, exam_block.id, nil, 3600)
      answer_content = %{"selected_option" => "A", "text" => "My reasoning"}

      {:ok, child} =
        Submissions.save_question_submission(
          parent,
          account.id,
          question_block.id,
          nil,
          answer_content
        )

      assert child.parent_submission_id == parent.id
      assert child.block_id == question_block.id
      assert child.content == answer_content
      assert child.status == :draft

      assert child.expires_at == nil
    end

    test "save_question_submission updates existing child submission for the same question", %{
      account: account,
      exam_block: exam_block,
      question_block: question_block
    } do
      {:ok, parent} = Submissions.start_exam_submission(account.id, exam_block.id, nil, 3600)

      {:ok, child1} =
        Submissions.save_question_submission(parent, account.id, question_block.id, nil, %{
          "answer" => "1"
        })

      {:ok, child2} =
        Submissions.save_question_submission(parent, account.id, question_block.id, nil, %{
          "answer" => "2"
        })

      assert child1.id == child2.id
      assert child2.content["answer"] == "2"
    end

    test "save_question_submission prevents saving after parent expiration", %{
      account: account,
      exam_block: exam_block,
      question_block: question_block
    } do
      expired_time = DateTime.add(DateTime.utc_now(), -10, :second)

      parent =
        %Submission{}
        |> Submission.changeset(%{
          account_id: account.id,
          block_id: exam_block.id,
          status: :pending,
          expires_at: expired_time
        })
        |> Repo.insert!()

      result =
        Submissions.save_question_submission(parent, account.id, question_block.id, nil, %{
          "answer" => "A"
        })

      assert result == {:error, :time_limit_exceeded}
    end

    test "get_active_exam_submission returns the latest pending attempt even if expired", %{
      account: account,
      exam_block: exam_block
    } do
      expired_time =
        DateTime.utc_now()
        |> DateTime.add(-10, :second)
        |> DateTime.truncate(:second)

      expired_sub =
        Repo.insert!(%Submission{
          account_id: account.id,
          block_id: exam_block.id,
          status: :pending,
          expires_at: expired_time
        })

      fetched = Submissions.get_active_exam_submission(account.id, exam_block.id)

      assert fetched != nil
      assert fetched.id == expired_sub.id
      assert DateTime.compare(DateTime.utc_now(), fetched.expires_at) == :gt
    end

    test "get_active_exam_submission returns nil if no pending attempt exists", %{
      account: account,
      exam_block: exam_block
    } do
      assert Submissions.get_active_exam_submission(account.id, exam_block.id) == nil
    end

    test "the scheduled worker grades saved answers and is safe to retry", %{
      account: account,
      exam_block: exam_block
    } do
      expired_time = DateTime.add(DateTime.utc_now(), -10, :second) |> DateTime.truncate(:second)

      q1 = %{
        "id" => Ecto.UUID.generate(),
        "content" => %{"question_type" => "exact_match", "correct_answer" => "4"}
      }

      expired_sub =
        Repo.insert!(%Submission{
          account_id: account.id,
          block_id: exam_block.id,
          status: :pending,
          expires_at: expired_time,
          content: %{"questions" => [q1]}
        })

      insert(:submission,
        account_id: account.id,
        block_id: q1["id"],
        parent_submission_id: expired_sub.id,
        status: :draft,
        content: %{"text_answer" => "4"}
      )

      Phoenix.PubSub.subscribe(Athena.PubSub, "submission:#{account.id}:#{exam_block.id}")

      assert :ok = perform_job(FinalizeExam, %{submission_id: expired_sub.id})
      assert_receive {:submission_updated, %{id: id, status: :time_limit_exceeded}}
      assert id == expired_sub.id

      assert :ok = perform_job(FinalizeExam, %{submission_id: expired_sub.id})
      refute_received {:submission_updated, _}

      result_sub = Repo.reload!(expired_sub)
      assert result_sub.status == :time_limit_exceeded
      assert result_sub.score == 100
    end

    test "get_or_create_exam_attempt refuses to reopen a timed-out attempt while the job is pending",
         %{
           account: account,
           exam_block: exam_block
         } do
      expired_time = DateTime.add(DateTime.utc_now(), -10, :second) |> DateTime.truncate(:second)
      course = insert(:course)

      expired_sub =
        Repo.insert!(%Submission{
          account_id: account.id,
          block_id: exam_block.id,
          status: :pending,
          expires_at: expired_time
        })

      assert {:error, :time_limit_exceeded} =
               Submissions.get_or_create_exam_attempt(
                 course.id,
                 account.id,
                 exam_block.id,
                 exam_block.type,
                 nil,
                 3600,
                 %{}
               )

      assert Repo.reload!(expired_sub).status == :pending
    end

    test "get_or_create_exam_attempt refuses a second attempt once the first is finished", %{
      account: account,
      exam_block: exam_block
    } do
      course = insert(:course)

      finished =
        insert(:submission,
          account_id: account.id,
          block_id: exam_block.id,
          status: :graded,
          score: 85,
          content: %{"questions" => []}
        )

      assert {:already_completed, result_sub} =
               Submissions.get_or_create_exam_attempt(
                 course.id,
                 account.id,
                 exam_block.id,
                 exam_block.type,
                 nil,
                 3600,
                 %{}
               )

      assert result_sub.id == finished.id

      # Confirms no second row was created (a naive `nil? -> create` check
      # based only on `get_active_exam_submission/2` would happily insert
      # another parent submission here, matching the reported "hit back
      # after finishing" bug).
      assert Repo.aggregate(Submission, :count) == 1
    end

    test "get_or_create_exam_attempt also refuses a re-attempt after an instructor rejects it",
         %{account: account, exam_block: exam_block} do
      course = insert(:course)

      rejected =
        insert(:submission,
          account_id: account.id,
          block_id: exam_block.id,
          status: :rejected,
          score: 0
        )

      assert {:already_completed, result_sub} =
               Submissions.get_or_create_exam_attempt(
                 course.id,
                 account.id,
                 exam_block.id,
                 exam_block.type,
                 nil,
                 3600,
                 %{}
               )

      assert result_sub.id == rejected.id
    end

    test "get_or_create_exam_attempt uses ticket logic for a ticket_exam block with slots", %{
      account: account
    } do
      ticket_block = insert(:block, type: "ticket_exam")
      course = insert(:course)
      lb1 = insert(:library_block, type: :quiz_question, tags: ["tag1"])
      lb2 = insert(:library_block, type: :quiz_question, tags: ["tag2"])

      insert(:course_library_block, course: course, library_block: lb1)
      insert(:course_library_block, course: course, library_block: lb2)

      exam_config = %{
        "time_limit" => 60,
        "slots" => [
          %{"id" => "slot1", "tags" => ["tag1"]},
          %{"id" => "slot2", "tags" => ["tag2"]}
        ]
      }

      {:ok, submission} =
        Submissions.get_or_create_exam_attempt(
          course.id,
          account.id,
          ticket_block.id,
          ticket_block.type,
          nil,
          3600,
          exam_config
        )

      assert submission.content["type"] == "ticket_exam"
      assert length(submission.content["questions"]) == 2

      # The stored attempt is a JSON snapshot, so its questions are plain
      # maps - the form every reader of `content["questions"]` expects,
      # including `Athena.Learning.Evaluator`.
      original_ids_in_questions =
        submission.content["questions"]
        |> Enum.map(fn q -> q["content"]["original_block_id"] end)

      assert lb1.id in original_ids_in_questions
      assert lb2.id in original_ids_in_questions

      assert_enqueued(
        worker: FinalizeExam,
        args: %{submission_id: submission.id},
        scheduled_at: submission.expires_at
      )

      assert {:snooze, delay} = perform_job(FinalizeExam, %{submission_id: submission.id})
      assert delay > 0
      assert Repo.reload!(submission).status == :pending

      submission
      |> Ecto.Changeset.change(expires_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert :ok = perform_job(FinalizeExam, %{submission_id: submission.id})
      assert Repo.reload!(submission).status == :time_limit_exceeded
    end

    test "get_or_create_exam_attempt uses quiz slot logic for a quiz_exam block with slots", %{
      account: account,
      exam_block: exam_block
    } do
      course = insert(:course)
      lb1 = insert(:library_block, type: :quiz_question, tags: ["tag1"])
      lb2 = insert(:library_block, type: :quiz_question, tags: ["tag2"])

      insert(:course_library_block, course: course, library_block: lb1)
      insert(:course_library_block, course: course, library_block: lb2)

      exam_config = %{
        "time_limit" => 60,
        "slots" => [
          %{"id" => "slot1", "tags" => ["tag1"], "count" => 1},
          %{"id" => "slot2", "tags" => ["tag2"], "count" => 1}
        ]
      }

      {:ok, submission} =
        Submissions.get_or_create_exam_attempt(
          course.id,
          account.id,
          exam_block.id,
          exam_block.type,
          nil,
          3600,
          exam_config
        )

      assert submission.content["type"] == "quiz_exam"
      assert length(submission.content["questions"]) == 2

      refute Enum.any?(
               submission.content["questions"],
               &Map.has_key?(&1["content"], "original_block_id")
             )
    end
  end

  describe "get_ticket_usage/2" do
    test "counts how often each library question was drawn, per cohort" do
      exam = insert(:block, type: :ticket_exam)
      cohort = insert(:cohort)
      other_cohort = insert(:cohort)

      ticket = fn ids ->
        %{
          "type" => "ticket_exam",
          "questions" =>
            Enum.map(ids, fn
              {:nested, id} -> %{"content" => %{"original_block_id" => id}}
              id -> %{"original_block_id" => id}
            end)
        }
      end

      insert(:submission, block_id: exam.id, cohort_id: cohort.id, content: ticket.(["a", "b"]))

      insert(:submission,
        block_id: exam.id,
        cohort_id: cohort.id,
        content: ticket.([{:nested, "a"}])
      )

      insert(:submission,
        block_id: exam.id,
        cohort_id: cohort.id,
        content: %{"type" => "ticket_exam"}
      )

      insert(:submission, block_id: exam.id, cohort_id: other_cohort.id, content: ticket.(["c"]))

      assert Submissions.get_ticket_usage(exam.id, cohort.id).counts == %{"a" => 2, "b" => 1}

      assert Submissions.get_ticket_usage(exam.id, nil).counts ==
               %{"a" => 2, "b" => 1, "c" => 1}
    end
  end

  describe "get_drafts/3" do
    test "returns the latest draft of each block, from cache or database" do
      user = insert(:account)
      [cached, stored, none] = insert_list(3, :block)

      DraftCache.save_draft(user.id, nil, cached.id, %{"text_answer" => "from cache"})

      insert(:submission,
        account_id: user.id,
        block_id: stored.id,
        status: :draft,
        content: %{"text_answer" => "older"},
        updated_at: DateTime.add(DateTime.utc_now(:second), -60, :second)
      )

      insert(:submission,
        account_id: user.id,
        block_id: stored.id,
        status: :draft,
        content: %{"text_answer" => "newer"}
      )

      drafts = Submissions.get_drafts(user.id, [cached.id, stored.id, none.id])

      assert drafts == %{
               cached.id => %{"text_answer" => "from cache"},
               stored.id => %{"text_answer" => "newer"}
             }

      assert DraftCache.get_draft(user.id, nil, stored.id) == %{"text_answer" => "newer"}
    end
  end
end
