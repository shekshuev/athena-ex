defmodule AthenaWeb.TeachingLive.GradingDetailTest do
  use AthenaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  import Athena.Factory
  alias Athena.Learning.Submission

  setup %{conn: conn} do
    role = insert(:role, permissions: ["grading.read", "grading.update", "cohorts.read"])
    admin = insert(:account, role: role)
    conn = init_test_session(conn, %{"account_id" => admin.id})
    %{conn: conn, admin: admin}
  end

  describe "Grading Detail (Single Question)" do
    test "renders exact_match read-only submission properly", %{conn: conn} do
      student = insert(:account, login: "hacker_boy")

      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "exact_match",
            "correct_answer" => "athena_flag",
            "body" => %{"text" => "Find the flag"}
          }
        )

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{"text_answer" => "athena_flag"},
          score: 100,
          status: :needs_review
        )

      {:ok, _lv, html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      assert html =~ "Submission from hacker_boy"

      assert html =~ "quiz question"
      assert html =~ "athena_flag"
      assert html =~ "Correct:"
      assert html =~ ~r/ disabled(?!:)/
    end

    test "renders open question (essay) properly", %{conn: conn} do
      student = insert(:account, login: "tolstoy")

      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "open",
            "body" => %{"text" => "Write an essay"}
          }
        )

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{"text_answer" => "War and Peace.\nVolume 1."},
          status: :needs_review
        )

      {:ok, lv, html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      assert html =~ "Submission from tolstoy"
      assert has_element?(lv, "p#open-answer-#{block.id}", ~r/War and Peace.\s+Volume 1./)
      refute has_element?(lv, "textarea[name=answer]")
      assert html =~ "Manual Review"
    end
  end

  describe "Grading Detail (Exam & Cheating)" do
    test "renders exam with questions, open review badges, and cheat violations", %{conn: conn} do
      student = insert(:account, login: "sneaky_student")

      q1 =
        insert(:block,
          type: :quiz_question,
          content: %{"question_type" => "open", "body" => %{"text" => "Question 1"}}
        )

      q2 =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "single",
            "options" => [%{"id" => "o1", "text" => "Opt 1"}]
          }
        )

      block = insert(:block, type: :quiz_exam)

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{
            "hard_evidence_count" => 2,
            "outlier_metrics" => %{},
            "risk_level" => "red",
            "questions" => [
              %{"id" => q1.id, "type" => "quiz_question", "content" => q1.content},
              %{"id" => q2.id, "type" => "quiz_question", "content" => q2.content}
            ]
          },
          status: :needs_review
        )

      insert(:submission,
        account_id: student.id,
        block_id: q1.id,
        parent_submission_id: sub.id,
        content: %{"text_answer" => "I don't know"},
        status: :needs_review
      )

      insert(:submission,
        account_id: student.id,
        block_id: q2.id,
        parent_submission_id: sub.id,
        content: %{"selected_choices" => ["o1"]},
        status: :graded
      )

      {:ok, _lv, html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      assert html =~ "sneaky_student"
      assert html =~ "Assessment Session"
      assert html =~ "I don&#39;t know"
      assert html =~ "Academic Integrity"
      assert html =~ "Scored signals: 2"
      assert html =~ "Priority review"
      assert html =~ "Manual Review"
    end

    test "shows a clean indicator when there is no evidence at all", %{conn: conn} do
      student = insert(:account)
      block = insert(:block, type: :quiz_exam)

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{
            "hard_evidence_count" => 0,
            "outlier_metrics" => %{},
            "risk_level" => "green",
            "questions" => [],
            "answers" => %{}
          },
          status: :needs_review
        )

      {:ok, _lv, html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      assert html =~ "Academic Integrity"
      assert html =~ "No scored signals"
    end

    test "clicking Learn more shows the points, what counted and the measurements", %{
      conn: conn
    } do
      student = insert(:account, login: "sneaky_student")
      block = insert(:block, type: :quiz_exam)

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{
            "hard_evidence_count" => 1,
            "outlier_metrics" => %{"paste_ratio" => 95.0},
            "risk_level" => "red",
            "points" => 4,
            "signals" => [
              %{"key" => "copy_attempt", "points" => 2, "value" => 1, "basis" => "count"},
              %{
                "key" => "paste_ratio",
                "points" => 2,
                "value" => 0.8,
                "percentile" => 95.0,
                "basis" => "percentile"
              }
            ],
            "event_counts" => %{"copy_attempt" => 1, "printscreen_attempt" => 0},
            "rates" => %{"paste_ratio" => 0.8},
            "metric_percentiles" => %{"paste_ratio" => 95.0},
            "elapsed_minutes" => 22.0,
            "heartbeat_silence_seconds" => 12,
            "away_incidents" => 1,
            "away_total_seconds" => 30,
            "questions" => [],
            "answers" => %{}
          },
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      refute has_element?(lv, "#proctoring-detail-modal")

      html =
        lv
        |> element("button[phx-click='open_proctoring_modal']")
        |> render_click()

      assert has_element?(lv, "#proctoring-detail-modal.modal-open")
      assert html =~ "Attempt monitoring and event history"
      assert html =~ "What counted"
      assert html =~ "4 points"
      assert html =~ "Copy events on the question"
      assert html =~ "95th percentile"

      html =
        lv
        |> element("#proctoring-detail-modal button", "Close")
        |> render_click()

      refute html =~ "Attempt monitoring and event history"
    end

    test "the Timeline tab lists what the student actually did", %{conn: conn} do
      student = insert(:account)
      section = insert(:section)
      block = insert(:block, section: section, type: :quiz_exam)
      started_at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-600, :second)

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{
            "risk_level" => "yellow",
            "hard_evidence_count" => 0,
            "outlier_metrics" => %{},
            "started_at" => DateTime.to_iso8601(started_at),
            "questions" => []
          },
          status: :needs_review
        )

      Athena.Engagement.record_events(student.id, nil, Ecto.UUID.generate(), [
        %{
          block_id: block.id,
          section_id: section.id,
          event_type: :tab_visible,
          payload: %{"duration_ms" => 45_000},
          occurred_at: DateTime.add(started_at, 300, :second)
        }
      ])

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv |> element("button[phx-click='open_proctoring_modal']") |> render_click()
      html = lv |> element("#proctoring-tab-timeline") |> render_click()

      assert has_element?(lv, "#proctoring-timeline")
      assert html =~ "Left the tab for 45s"
      assert html =~ "+00:04:15"
    end

    test "a teacher can record a review that stays on the submission", %{conn: conn} do
      student = insert(:account)
      block = insert(:block, type: :quiz_exam)

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{
            "risk_level" => "red",
            "hard_evidence_count" => 0,
            "outlier_metrics" => %{},
            "questions" => []
          },
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")
      lv |> element("button[phx-click='open_proctoring_modal']") |> render_click()

      lv
      |> form("#proctoring-review-form", review: %{note: "Spoke to them, router crashed."})
      |> render_submit(%{"status" => "dismissed"})

      review = Athena.Repo.get!(Submission, sub.id).content["proctoring_review"]
      assert review["status"] == "dismissed"
      assert review["note"] == "Spoke to them, router crashed."
      assert review["by"] not in [nil, ""]

      # The recorded signals themselves are untouched.
      assert Athena.Repo.get!(Submission, sub.id).content["risk_level"] == "red"
    end

    test "a verdict stored before the points model carries a notice; a current one does not",
         %{conn: conn} do
      student = insert(:account)
      block = insert(:block, type: :quiz_exam)

      legacy =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{"risk_level" => "green", "hard_evidence_count" => 0, "questions" => []},
          status: :needs_review
        )

      current =
        insert(:submission,
          account_id: insert(:account).id,
          block_id: block.id,
          content: %{
            "risk_level" => "green",
            "points" => 0,
            "signals" => [],
            "scoring_version" => 2,
            "questions" => []
          },
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{legacy.id}")
      assert has_element?(lv, "#proctoring-legacy-notice")

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{current.id}")
      refute has_element?(lv, "#proctoring-legacy-notice")
    end

    test "a recorded review shows on the grading panel without opening the modal", %{conn: conn} do
      student = insert(:account)
      block = insert(:block, type: :quiz_exam)

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{
            "risk_level" => "yellow",
            "hard_evidence_count" => 0,
            "outlier_metrics" => %{},
            "questions" => []
          },
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")
      refute has_element?(lv, "#proctoring-review-summary")

      lv |> element("button[phx-click='open_proctoring_modal']") |> render_click()

      lv
      |> form("#proctoring-review-form", review: %{note: "Saw the phone on camera."})
      |> render_submit(%{"status" => "confirmed"})

      # The decision replaces the automatic colour - never both at once.
      refute has_element?(lv, ".proctoring-risk-badge > .badge")
      assert has_element?(lv, ".proctoring-risk-badge .proctoring-review-badge .badge")

      # Modal closed, decision visible on the page itself.
      refute has_element?(lv, "#proctoring-detail-modal")
      assert has_element?(lv, "#proctoring-review-summary", "Saw the phone on camera.")
      assert has_element?(lv, ".proctoring-review-badge")

      # And it survives a reopen.
      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")
      assert has_element?(lv, "#proctoring-review-summary", "Saw the phone on camera.")
    end

    test "does not render the academic integrity panel for a non-exam submission", %{
      conn: conn
    } do
      student = insert(:account)

      block =
        insert(:block,
          type: :quiz_question,
          content: %{"question_type" => "open", "body" => %{"text" => "No tracking here"}}
        )

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{"text_answer" => "answer"},
          status: :needs_review
        )

      {:ok, _lv, html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      refute html =~ "Academic Integrity"
    end

    test "recalculates overall score when a child question score is changed", %{
      conn: conn
    } do
      course = insert(:course)
      student = insert(:account, login: "student_math")
      s1 = insert(:section, course: course)

      q1 =
        insert(:block, section: s1, type: :quiz_question, content: %{"question_type" => "open"})

      q2 =
        insert(:block, section: s1, type: :quiz_question, content: %{"question_type" => "open"})

      questions = [
        %{"id" => q1.id, "type" => "quiz_question", "content" => q1.content},
        %{"id" => q2.id, "type" => "quiz_question", "content" => q2.content}
      ]

      parent_block = insert(:block, section: s1, type: :quiz_exam)

      parent_sub =
        insert(:submission,
          account_id: student.id,
          block_id: parent_block.id,
          status: :needs_review,
          score: 0,
          content: %{"questions" => questions}
        )

      insert(:submission,
        account_id: student.id,
        block_id: q1.id,
        parent_submission_id: parent_sub.id,
        status: :needs_review,
        score: 0
      )

      insert(:submission,
        account_id: student.id,
        block_id: q2.id,
        parent_submission_id: parent_sub.id,
        status: :needs_review,
        score: 0
      )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{parent_sub.id}")

      html =
        lv
        |> form("#grading-form")
        |> render_change(%{"child_grades" => %{q1.id => %{"score" => "100", "feedback" => ""}}})

      assert html =~ "value=\"50\""
    end

    test "renders ticket_exam with questions and open review badges", %{conn: conn} do
      student = insert(:account, login: "ticket_student")

      q1 =
        insert(:block,
          type: :quiz_question,
          content: %{"question_type" => "open", "body" => %{"text" => "Ticket Q1"}}
        )

      block = insert(:block, type: :ticket_exam)

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          content: %{
            "questions" => [
              %{"id" => q1.id, "type" => "quiz_question", "content" => q1.content}
            ]
          },
          status: :needs_review
        )

      insert(:submission,
        account_id: student.id,
        block_id: q1.id,
        parent_submission_id: sub.id,
        content: %{"text_answer" => "Ticket answer"},
        status: :needs_review
      )

      {:ok, _lv, html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      assert html =~ "Ticket Assessment"
      assert html =~ "ticket_student"
      assert html =~ "Ticket Q1"
      assert html =~ "Ticket answer"
      assert html =~ "Manual Review"
    end

    test "recalculates overall score for ticket_exam when a child question score is changed", %{
      conn: conn
    } do
      course = insert(:course)
      student = insert(:account, login: "student_ticket_math")
      s1 = insert(:section, course: course)

      q1 =
        insert(:block, section: s1, type: :quiz_question, content: %{"question_type" => "open"})

      questions = [
        %{"id" => q1.id, "type" => "quiz_question", "content" => q1.content}
      ]

      parent_block = insert(:block, section: s1, type: :ticket_exam)

      parent_sub =
        insert(:submission,
          account_id: student.id,
          block_id: parent_block.id,
          status: :needs_review,
          score: 0,
          content: %{"questions" => questions}
        )

      insert(:submission,
        account_id: student.id,
        block_id: q1.id,
        parent_submission_id: parent_sub.id,
        status: :needs_review,
        score: 0
      )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{parent_sub.id}")

      html =
        lv
        |> form("#grading-form")
        |> render_change(%{"child_grades" => %{q1.id => %{"score" => "100", "feedback" => ""}}})

      assert html =~ "value=\"100\""
    end
  end

  describe "Grading Action" do
    test "saves grade, updates feedback, sets status to graded, and redirects", %{conn: conn} do
      student = insert(:account)
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          score: 0,
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv
      |> form("#grading-form", %{"score" => "85", "feedback" => "Good essay, bro!"})
      |> render_submit(%{"action" => "grade"})
      |> follow_redirect(conn, ~p"/teaching/grading")

      updated_sub = Athena.Repo.get!(Submission, sub.id)

      assert updated_sub.score == 85
      assert updated_sub.feedback == "Good essay, bro!"
      assert updated_sub.status == :graded
    end

    test "grading a manually-reviewed gate to a passing score completes the block",
         %{conn: conn} do
      student = insert(:account)

      block =
        insert(:block,
          type: :file_assignment,
          completion_rule: %Athena.Content.CompletionRule{type: :pass_auto_grade, min_score: 60}
        )

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          score: 0,
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv
      |> form("#grading-form", %{"score" => "75", "feedback" => "Nice work"})
      |> render_submit(%{"action" => "grade"})
      |> follow_redirect(conn, ~p"/teaching/grading")

      assert Athena.Repo.get_by(Athena.Learning.BlockProgress,
               account_id: student.id,
               block_id: block.id,
               status: :completed
             )
    end

    test "grading an optional (non-gating) quiz question to a perfect score still completes it",
         %{conn: conn} do
      student = insert(:account)

      block =
        insert(:block,
          type: :quiz_question,
          content: %{"question_type" => "open"},
          completion_rule: %Athena.Content.CompletionRule{type: :none}
        )

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          score: 0,
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv
      |> form("#grading-form", %{"score" => "100", "feedback" => "Perfect"})
      |> render_submit(%{"action" => "grade"})

      assert Athena.Repo.get_by(Athena.Learning.BlockProgress,
               account_id: student.id,
               block_id: block.id,
               status: :completed
             )
    end

    test "grading an optional quiz question below full marks does not complete it", %{
      conn: conn
    } do
      student = insert(:account)

      block =
        insert(:block,
          type: :quiz_question,
          content: %{"question_type" => "open"},
          completion_rule: %Athena.Content.CompletionRule{type: :none}
        )

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          score: 0,
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv
      |> form("#grading-form", %{"score" => "85", "feedback" => "Good but not perfect"})
      |> render_submit(%{"action" => "grade"})

      refute Athena.Repo.get_by(Athena.Learning.BlockProgress,
               account_id: student.id,
               block_id: block.id
             )
    end

    test "reject action saves feedback, sets score to 0, status to rejected, and redirects", %{
      conn: conn
    } do
      student = insert(:account)
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})

      sub =
        insert(:submission,
          account_id: student.id,
          block_id: block.id,
          score: 0,
          status: :needs_review
        )

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv
      |> form("#grading-form", %{"score" => "85", "feedback" => "Very bad!"})
      |> render_submit(%{"action" => "reject"})

      assert_redirect(lv, "/teaching/grading")

      updated_sub = Athena.Repo.get!(Athena.Learning.Submission, sub.id)
      assert updated_sub.status == :rejected
      assert updated_sub.score == 0
      assert updated_sub.feedback == "Very bad!"
    end
  end

  describe "Grading an exam's questions" do
    setup do
      student = insert(:account)
      section = insert(:section, course: insert(:course))

      q1 =
        insert(:block,
          section: section,
          type: :quiz_question,
          content: %{"question_type" => "open"}
        )

      q2 =
        insert(:block,
          section: section,
          type: :quiz_question,
          content: %{"question_type" => "open"}
        )

      exam = insert(:block, section: section, type: :quiz_exam)

      parent =
        insert(:submission,
          account_id: student.id,
          block_id: exam.id,
          status: :needs_review,
          score: 0,
          content: %{
            "questions" => [
              %{"id" => q1.id, "type" => "quiz_question", "content" => q1.content},
              %{"id" => q2.id, "type" => "quiz_question", "content" => q2.content}
            ]
          }
        )

      children =
        for q <- [q1, q2] do
          insert(:submission,
            account_id: student.id,
            block_id: q.id,
            parent_submission_id: parent.id,
            status: :needs_review,
            score: 0
          )
        end

      %{parent: parent, q1: q1, q2: q2, children: children}
    end

    test "per-question scores and comments are saved and shown again on reopen", ctx do
      %{conn: conn, parent: parent, q1: q1, q2: q2} = ctx

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{parent.id}")

      lv
      |> form("#grading-form", %{"score" => "50", "feedback" => "Overall comment"})
      |> render_submit(%{
        "action" => "grade",
        "child_grades" => %{
          q1.id => %{"score" => "100", "feedback" => "Perfect"},
          q2.id => %{"score" => "0", "feedback" => "Missed the point"}
        }
      })

      children = Athena.Learning.get_child_submissions(parent.id)
      assert children[q1.id].score == 100
      assert children[q1.id].feedback == "Perfect"
      assert children[q1.id].status == :graded
      assert children[q2.id].feedback == "Missed the point"

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{parent.id}")

      assert has_element?(lv, ~s|input[name="child_grades[#{q1.id}][score]"][value="100"]|)
      assert render(lv) =~ "Perfect"
      assert render(lv) =~ "Missed the point"
      assert render(lv) =~ "Overall comment"
    end

    test "a question left out of the form keeps its stored comment", ctx do
      %{conn: conn, parent: parent, q1: q1, q2: q2, children: [c1, _c2]} = ctx

      {:ok, _} = Athena.Learning.update_submission(ctx.admin, c1, %{"feedback" => "Keep me"})

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{parent.id}")

      lv
      |> form("#grading-form", %{"score" => "10", "feedback" => ""})
      |> render_submit(%{
        "action" => "grade",
        "child_grades" => %{q1.id => %{"score" => "10"}, q2.id => %{"score" => "10"}}
      })

      assert Athena.Learning.get_child_submissions(parent.id)[q1.id].feedback == "Keep me"
    end
  end

  describe "Permissions & ACL" do
    test "redirects if user lacks grading.update permission", %{conn: conn} do
      role = insert(:role, permissions: [])
      limited_user = insert(:account, role: role)
      conn = init_test_session(conn, %{"account_id" => limited_user.id})

      student = insert(:account)
      block = insert(:block)
      sub = insert(:submission, account_id: student.id, block_id: block.id)

      assert {:error, redirect} = live(conn, ~p"/teaching/grading/#{sub.id}")

      case redirect do
        {:redirect, %{to: _path}} -> assert true
        {:live_redirect, %{to: _path}} -> assert true
        _ -> flunk("Expected a redirect due to lack of permissions")
      end
    end
  end

  describe "Deleting Submissions (Rollback)" do
    test "renders the Delete & Rollback button and opens modal", %{conn: conn} do
      student = insert(:account)
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})
      sub = insert(:submission, account_id: student.id, block_id: block.id)

      {:ok, lv, html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      assert html =~ "Delete Submission"
      assert html =~ "open_delete_modal"

      html =
        lv
        |> element("button[phx-click='open_delete_modal']")
        |> render_click()

      assert html =~ "Delete Submission"

      assert html =~
               "Are you sure? This will delete the submission and may lock the next lesson part for the student."
    end

    test "deletes individual submission, broadcasts to user, and redirects", %{
      conn: conn,
      admin: admin
    } do
      student = insert(:account)
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})

      sub = insert(:submission, account_id: student.id, block_id: block.id, cohort_id: nil)

      Phoenix.PubSub.subscribe(Athena.PubSub, "user_progress:#{student.id}")

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv
      |> element("button[phx-click='open_delete_modal']")
      |> render_click()

      render_hook(lv, "confirm_delete_submission")

      assert_redirect(lv, "/teaching/grading")

      assert_receive :user_progress_updated

      assert_raise Ecto.NoResultsError, fn ->
        Athena.Learning.Submissions.get_submission!(admin, sub.id)
      end
    end

    test "deletes team submission, broadcasts to team, and redirects", %{
      conn: conn,
      admin: admin
    } do
      student = insert(:account)
      team = insert(:cohort, type: :team)
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})

      sub = insert(:submission, account_id: student.id, block_id: block.id, cohort_id: team.id)

      Phoenix.PubSub.subscribe(Athena.PubSub, "team_progress:#{team.id}")

      {:ok, lv, _html} = live(conn, ~p"/teaching/grading/#{sub.id}")

      lv
      |> element("button[phx-click='open_delete_modal']")
      |> render_click()

      render_hook(lv, "confirm_delete_submission")

      assert_redirect(lv, "/teaching/grading")
      assert_receive :team_progress_updated

      assert_raise Ecto.NoResultsError, fn ->
        Athena.Learning.Submissions.get_submission!(admin, sub.id)
      end
    end
  end
end
