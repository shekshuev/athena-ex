defmodule AthenaWeb.LearnLive.ExamTest do
  use AthenaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Athena.Factory
  import Ecto.Query
  alias Athena.Learning.Workers.FinalizeExam

  setup %{conn: conn} do
    user = insert(:account)
    conn = init_test_session(conn, %{"account_id" => user.id})

    course = insert(:course)
    insert(:enrollment, account_id: user.id, course_id: course.id)
    section = insert(:section, course: course)

    %{conn: conn, user: user, course: course, section: section}
  end

  defp generate_dummy_questions() do
    [
      %{
        "id" => Ecto.UUID.generate(),
        "type" => "quiz_question",
        "content" => %{"question_type" => "exact_match", "body" => %{"text" => "What is 2+2?"}}
      },
      %{
        "id" => Ecto.UUID.generate(),
        "type" => "quiz_question",
        "content" => %{
          "question_type" => "single",
          "body" => %{"text" => "Is water wet?"},
          "options" => [
            %{"id" => "opt1", "text" => "Yes", "is_correct" => true},
            %{"id" => "opt2", "text" => "No", "is_correct" => false}
          ]
        }
      },
      %{
        "id" => Ecto.UUID.generate(),
        "type" => "quiz_question",
        "content" => %{"question_type" => "open", "body" => %{"text" => "Write an essay."}}
      }
    ]
  end

  describe "Access & Mount" do
    test "mounts successfully with a pending submission and renders questions", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 3})
      questions = generate_dummy_questions()

      insert(:submission,
        account_id: user.id,
        block_id: block.id,
        status: :pending,
        expires_at:
          DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
        content: %{
          "type" => "quiz_exam",
          "started_at" => DateTime.utc_now(),
          "questions" => questions
        }
      )

      {:ok, _lv, html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      assert html =~ "Assessment Session"
      assert html =~ "What is 2+2?"
      assert html =~ "Type your answer..."
      assert html =~ "Next"
    end
  end

  describe "Question weights" do
    test "a heavier question counts for more of the final score", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 2})

      # 300 + 100 points: getting only the expensive one right is 75%, not
      # the 50% an unweighted average would give.
      questions = [
        %{
          "id" => Ecto.UUID.generate(),
          "type" => "quiz_question",
          "points" => 300,
          "content" => %{
            "question_type" => "exact_match",
            "body" => %{"text" => "Hard one"},
            "correct_answer" => "right"
          }
        },
        %{
          "id" => Ecto.UUID.generate(),
          "type" => "quiz_question",
          "points" => 100,
          "content" => %{
            "question_type" => "exact_match",
            "body" => %{"text" => "Easy one"},
            "correct_answer" => "right"
          }
        }
      ]

      [hard_id, easy_id] = Enum.map(questions, & &1["id"])

      insert(:submission,
        account_id: user.id,
        block_id: block.id,
        status: :pending,
        expires_at:
          DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
        content: %{
          "type" => "quiz_exam",
          "started_at" => DateTime.utc_now(),
          "questions" => questions
        }
      )

      {:ok, lv, _html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      lv |> form("#exam-quiz-#{hard_id}", %{"answer" => "right"}) |> render_submit()
      lv |> form("#exam-quiz-#{easy_id}", %{"answer" => "wrong"}) |> render_submit()
      lv |> render_click("finish_exam", %{})

      assert %{score: 75} =
               Athena.Repo.get_by(Athena.Learning.Submission,
                 account_id: user.id,
                 block_id: block.id
               )
    end

    test "unweighted questions stay a plain average", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 2})

      questions =
        for text <- ["One", "Two"] do
          %{
            "id" => Ecto.UUID.generate(),
            "type" => "quiz_question",
            "content" => %{
              "question_type" => "exact_match",
              "body" => %{"text" => text},
              "correct_answer" => "right"
            }
          }
        end

      [first_id, second_id] = Enum.map(questions, & &1["id"])

      insert(:submission,
        account_id: user.id,
        block_id: block.id,
        status: :pending,
        expires_at:
          DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
        content: %{
          "type" => "quiz_exam",
          "started_at" => DateTime.utc_now(),
          "questions" => questions
        }
      )

      {:ok, lv, _html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      lv |> form("#exam-quiz-#{first_id}", %{"answer" => "right"}) |> render_submit()
      lv |> form("#exam-quiz-#{second_id}", %{"answer" => "wrong"}) |> render_submit()
      lv |> render_click("finish_exam", %{})

      assert %{score: 50} =
               Athena.Repo.get_by(Athena.Learning.Submission,
                 account_id: user.id,
                 block_id: block.id
               )
    end
  end

  describe "A competition team's shared attempt" do
    test "a teammate holding it is turned away instead of getting a paper of their own", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      team = insert(:cohort, type: :team)
      insert(:enrollment, course_id: course.id, cohort_id: team.id)
      insert(:cohort_membership, account_id: user.id, cohort_id: team.id)

      holder = insert(:account)
      insert(:cohort_membership, account_id: holder.id, cohort_id: team.id)

      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 3})

      insert(:submission,
        account_id: holder.id,
        cohort_id: team.id,
        block_id: block.id,
        status: :pending,
        heartbeat_at: DateTime.utc_now() |> DateTime.truncate(:second),
        expires_at:
          DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
        content: %{"type" => "quiz_exam", "questions" => []}
      )

      result = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")
      assert {:error, {:live_redirect, %{to: to}}} = result
      assert to == "/learn/courses/#{course.id}/play/#{section.id}"

      {:ok, _lv, html} = follow_redirect(result, conn)
      assert html =~ Athena.Identity.display_name(holder)

      # Still exactly one attempt: the team's.
      assert Athena.Repo.aggregate(
               from(s in Athena.Learning.Submission,
                 where: s.block_id == ^block.id and is_nil(s.parent_submission_id)
               ),
               :count
             ) == 1
    end
  end

  describe "Re-entering after finishing (e.g. via the browser back button)" do
    test "redirects instead of silently starting a brand new attempt", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 3})

      finished =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :graded,
          score: 90,
          content: %{"type" => "quiz_exam", "questions" => []}
        )

      result = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")
      assert {:error, {:live_redirect, %{to: to}}} = result
      assert to == "/learn/courses/#{course.id}/play/#{section.id}"

      {:ok, _lv, html} = follow_redirect(result, conn)
      assert html =~ "already completed"

      assert Athena.Repo.aggregate(Athena.Learning.Submission, :count) == 1
      assert Athena.Repo.reload!(finished).score == 90
    end
  end

  describe "Instructor terminates a live attempt" do
    test "rejecting from the grading screen ends the session immediately, without re-grading it",
         %{conn: conn, course: course, section: section, user: user} do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 3})
      questions = generate_dummy_questions()

      submission =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :pending,
          expires_at:
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
          content: %{
            "type" => "quiz_exam",
            "started_at" => DateTime.utc_now(),
            "questions" => questions
          }
        )

      {:ok, lv, _html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      teacher_role = insert(:role, permissions: ["grading.read", "grading.update"])
      teacher = insert(:account, role: teacher_role)

      {:ok, rejected} =
        Athena.Learning.update_submission(teacher, submission, %{
          "score" => "0",
          "feedback" => "Caught copying answers.",
          "status" => "rejected"
        })

      assert rejected.status == :rejected

      assert_redirect(lv, ~p"/learn/courses/#{course.id}/play/#{section.id}")

      # The teacher's own write set the final grade - the student leaving
      # must not trigger a second, auto-computed grade over it.
      assert Athena.Repo.reload!(submission).feedback == "Caught copying answers."
    end
  end

  describe "Exam Navigation & Autosave" do
    setup %{conn: conn, course: course, section: section, user: user} do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 3})
      questions = generate_dummy_questions()
      q1_id = Enum.at(questions, 0)["id"]
      q2_id = Enum.at(questions, 1)["id"]
      q3_id = Enum.at(questions, 2)["id"]

      sub =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :pending,
          expires_at:
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
          content: %{
            "type" => "quiz_exam",
            "started_at" => DateTime.utc_now(),
            "questions" => questions
          }
        )

      {:ok, lv, _html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      %{lv: lv, block: block, sub: sub, q1_id: q1_id, q2_id: q2_id, q3_id: q3_id, user: user}
    end

    test "saves answer via child submission, highlights navigation, and navigates to next question",
         %{
           lv: lv,
           sub: sub,
           q1_id: q1_id,
           user: user
         } do
      lv
      |> form("#exam-quiz-#{q1_id}", %{"answer" => "4"})
      |> render_change()

      child_sub =
        Athena.Repo.get_by!(Athena.Learning.Submission,
          parent_submission_id: sub.id,
          block_id: q1_id,
          account_id: user.id
        )

      assert child_sub.content["text_answer"] == "4"

      html =
        lv
        |> form("#exam-quiz-#{q1_id}", %{"answer" => "4"})
        |> render_submit()

      assert html =~ "Is water wet?"
      assert html =~ "Yes"

      assert html =~ ~r/phx-value-index="0"[^>]*bg-success\/10/
    end

    test "jumps to specific question and renders finish button on last question when all answered",
         %{
           lv: lv,
           q1_id: q1_id,
           q2_id: q2_id,
           q3_id: q3_id
         } do
      lv |> form("#exam-quiz-#{q1_id}", %{"answer" => "4"}) |> render_change()

      lv |> element("button[phx-click='jump_to'][phx-value-index='1']") |> render_click()
      lv |> form("#exam-quiz-#{q2_id}", %{"answer" => "opt1"}) |> render_change()

      _html = render_click(lv, "jump_to", %{"index" => "2"})

      lv |> form("#exam-quiz-#{q3_id}", %{"answer" => "My essay"}) |> render_change()

      html = render(lv)

      assert html =~ "Write an essay."
      assert html =~ "Finish &amp; Submit"
      refute html =~ "Next <span class=\"hero-arrow-right"
    end

    test "highlights current question in navigation", %{lv: lv} do
      html = render_click(lv, "jump_to", %{"index" => "1"})

      assert html =~ ~r/phx-value-index="1"[^>]*bg-primary text-primary-content/
    end
  end

  describe "Matching question in exam" do
    test "saves matching answer via child submission and grades it correctly", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      pair1_id = Ecto.UUID.generate()
      pair2_id = Ecto.UUID.generate()
      q_id = Ecto.UUID.generate()

      questions = [
        %{
          "id" => q_id,
          "type" => "quiz_question",
          "content" => %{
            "question_type" => "matching",
            "body" => %{"text" => "Match the terms"},
            "pairs" => [
              %{"id" => pair1_id, "left" => "Alpha", "right" => "One"},
              %{"id" => pair2_id, "left" => "Beta", "right" => "Two"}
            ]
          }
        }
      ]

      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 1})

      sub =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :pending,
          expires_at:
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
          content: %{
            "type" => "quiz_exam",
            "started_at" => DateTime.utc_now(),
            "questions" => questions
          }
        )

      {:ok, lv, html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      assert html =~ "drag-handle"
      assert html =~ ~s(data-id="#{pair1_id}")

      # With exactly 2 pairs, the initial shuffle is guaranteed to start in the wrong
      # order (see initial_matching_order/3's anti-trivial-solve swap) – one drag
      # brings it to the correct order.
      render_hook(lv, "reorder_matching_answer", %{"old_index" => 0, "new_index" => 1})

      child_sub =
        Athena.Repo.get_by!(Athena.Learning.Submission,
          parent_submission_id: sub.id,
          block_id: q_id,
          account_id: user.id
        )

      assert child_sub.content["matches"] == [pair1_id, pair2_id]

      lv
      |> form("#exam-quiz-#{q_id}", %{})
      |> render_submit()

      res =
        Athena.Learning.Evaluator.evaluate_sync(
          Athena.Repo.get!(Athena.Learning.Submission, sub.id)
        )

      assert res.score == 100
    end
  end

  describe "Time Limit Exceeded" do
    test "shows the worker's timeout result in an open exam",
         %{conn: conn, course: course, section: section, user: user} do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 2})

      q1 = %{
        "id" => Ecto.UUID.generate(),
        "type" => "quiz_question",
        "content" => %{
          "question_type" => "exact_match",
          "body" => %{"text" => "What is 2+2?"},
          "correct_answer" => "4"
        }
      }

      q2 = %{
        "id" => Ecto.UUID.generate(),
        "type" => "quiz_question",
        "content" => %{
          "question_type" => "exact_match",
          "body" => %{"text" => "What is 3+3?"},
          "correct_answer" => "6"
        }
      }

      parent =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :pending,
          expires_at: DateTime.add(DateTime.utc_now(:second), 3600, :second),
          content: %{"type" => "quiz_exam", "questions" => [q1, q2]}
        )

      # Answered correctly (still :draft - only finalization grades it, same
      # as a normal in-time submit).
      insert(:submission,
        account_id: user.id,
        block_id: q1["id"],
        parent_submission_id: parent.id,
        status: :draft,
        content: %{"text_answer" => "4"}
      )

      # q2 left unanswered entirely - the finalizer must backfill a blank
      # child submission for it without crashing on the expired time limit.

      assert {:ok, view, _html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      parent
      |> Ecto.Changeset.change(expires_at: DateTime.utc_now(:second))
      |> Athena.Repo.update!()

      assert :ok = FinalizeExam.perform(%Oban.Job{args: %{"submission_id" => parent.id}})
      assert_redirect(view, ~p"/learn/courses/#{course.id}/play/#{section.id}")

      reloaded = Athena.Repo.get!(Athena.Learning.Submission, parent.id)
      assert reloaded.status == :time_limit_exceeded
      assert reloaded.score == 50
    end

    test "flags manually-gradeable answers for review while still timing out the attempt", %{
      section: section,
      user: user
    } do
      block = insert(:block, section: section, type: :quiz_exam, content: %{"count" => 1})

      q1 = %{
        "id" => Ecto.UUID.generate(),
        "type" => "quiz_question",
        "content" => %{"question_type" => "open", "body" => %{"text" => "Write an essay."}}
      }

      parent =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :pending,
          expires_at:
            DateTime.utc_now() |> DateTime.add(-10, :second) |> DateTime.truncate(:second),
          content: %{"type" => "quiz_exam", "questions" => [q1]}
        )

      assert :ok = FinalizeExam.perform(%Oban.Job{args: %{"submission_id" => parent.id}})

      reloaded = Athena.Repo.get!(Athena.Learning.Submission, parent.id)
      assert reloaded.status == :time_limit_exceeded

      [essay_sub] = Athena.Learning.Submissions.get_child_submissions(parent.id) |> Map.values()
      assert essay_sub.status == :needs_review
    end
  end

  describe "Exam completion" do
    test "finishing a fully auto-graded exam that passes the gate marks the block completed", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      block =
        insert(:block,
          section: section,
          type: :quiz_exam,
          content: %{"count" => 2},
          completion_rule: %Athena.Content.CompletionRule{type: :pass_auto_grade, min_score: 60}
        )

      questions = [
        %{
          "id" => Ecto.UUID.generate(),
          "type" => "quiz_question",
          "content" => %{
            "question_type" => "exact_match",
            "body" => %{"text" => "What is 2+2?"},
            "correct_answer" => "4"
          }
        },
        %{
          "id" => Ecto.UUID.generate(),
          "type" => "quiz_question",
          "content" => %{
            "question_type" => "exact_match",
            "body" => %{"text" => "What is 3+3?"},
            "correct_answer" => "6"
          }
        }
      ]

      q1_id = Enum.at(questions, 0)["id"]
      q2_id = Enum.at(questions, 1)["id"]

      parent =
        insert(:submission,
          account_id: user.id,
          block_id: block.id,
          status: :pending,
          expires_at:
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
          content: %{
            "type" => "quiz_exam",
            "started_at" => DateTime.utc_now(),
            "questions" => questions
          }
        )

      {:ok, job} =
        Oban.insert(
          FinalizeExam.new(%{submission_id: parent.id}, scheduled_at: parent.expires_at)
        )

      job = Athena.Repo.reload!(job)
      {:ok, lv, _html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      lv |> form("#exam-quiz-#{q1_id}", %{"answer" => "4"}) |> render_submit()
      lv |> form("#exam-quiz-#{q2_id}", %{"answer" => "6"}) |> render_submit()

      lv
      |> render_click("finish_exam", %{})

      refute Athena.Repo.get(Oban.Job, job.id)
      assert Athena.Repo.reload!(parent).status == :graded
      assert :ok = FinalizeExam.perform(job)
      assert Athena.Repo.reload!(parent).status == :graded

      assert Athena.Repo.get_by(Athena.Learning.BlockProgress,
               account_id: user.id,
               block_id: block.id,
               status: :completed
             )
    end

    test "finishing a fully auto-graded exam that fails the gate does not complete the block", %{
      conn: conn,
      course: course,
      section: section,
      user: user
    } do
      block =
        insert(:block,
          section: section,
          type: :quiz_exam,
          content: %{"count" => 1},
          completion_rule: %Athena.Content.CompletionRule{type: :pass_auto_grade, min_score: 60}
        )

      questions = [
        %{
          "id" => Ecto.UUID.generate(),
          "type" => "quiz_question",
          "content" => %{
            "question_type" => "exact_match",
            "body" => %{"text" => "What is 2+2?"},
            "correct_answer" => "4"
          }
        }
      ]

      q1_id = Enum.at(questions, 0)["id"]

      insert(:submission,
        account_id: user.id,
        block_id: block.id,
        status: :pending,
        expires_at:
          DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
        content: %{
          "type" => "quiz_exam",
          "started_at" => DateTime.utc_now(),
          "questions" => questions
        }
      )

      {:ok, lv, _html} = live(conn, ~p"/learn/courses/#{course.id}/exam/#{block.id}")

      lv |> form("#exam-quiz-#{q1_id}", %{"answer" => "wrong"}) |> render_submit()

      lv
      |> render_click("finish_exam", %{})

      refute Athena.Repo.get_by(Athena.Learning.BlockProgress,
               account_id: user.id,
               block_id: block.id
             )
    end
  end

  describe "Returning to where the exam was started from" do
    test "finishing an exam started from a non-first section returns there, not the course's first section",
         %{conn: conn, course: course, user: user} do
      _first_section = insert(:section, course: course, order: 0)
      second_section = insert(:section, course: course, order: 1)

      block =
        insert(:block, section: second_section, type: :quiz_exam, content: %{"count" => 1})

      question = %{
        "id" => Ecto.UUID.generate(),
        "type" => "quiz_question",
        "content" => %{
          "question_type" => "exact_match",
          "body" => %{"text" => "What is 2+2?"},
          "correct_answer" => "4"
        }
      }

      insert(:submission,
        account_id: user.id,
        block_id: block.id,
        status: :pending,
        expires_at:
          DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
        content: %{
          "type" => "quiz_exam",
          "started_at" => DateTime.utc_now(),
          "questions" => [question]
        }
      )

      {:ok, player_lv, _html} =
        live(conn, ~p"/learn/courses/#{course.id}/play/#{second_section.id}")

      {:ok, exam_lv, _html} =
        player_lv
        |> element("button[phx-click='continue_exam']")
        |> render_click()
        |> follow_redirect(conn)

      exam_lv |> form("#exam-quiz-#{question["id"]}", %{"answer" => "4"}) |> render_submit()
      exam_lv |> render_click("finish_exam", %{})

      assert_redirect(exam_lv, ~p"/learn/courses/#{course.id}/play/#{second_section.id}")
    end
  end
end
