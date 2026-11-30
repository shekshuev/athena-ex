defmodule AthenaWeb.BlockComponentsTest do
  use AthenaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Phoenix.Component
  import AthenaWeb.BlockComponents

  import Athena.Factory

  describe "content_block/1 :text" do
    setup do
      block = insert(:block, type: :text, content: %{"text" => "Some amazing text content"})
      %{block: block}
    end

    test "renders text block in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "tiptap-edit-#{block.id}"
      assert html =~ "Some amazing text content"
      assert html =~ "border-primary"
      assert html =~ "border-2"
    end

    test "the toolbar and its editor-wrapper carry stable, block-scoped ids in :edit mode", %{
      block: block
    } do
      # Regression test: on the Builder canvas every block renders its own
      # always-live TiptapEditor + toolbar simultaneously, and reordering
      # blocks (see `AthenaWeb.StudioLive.Builder`) re-renders this
      # comprehension. The editor itself is `phx-update="ignore"` and was
      # already correctly re-keyed by morphdom via its own id - but its
      # sibling toolbar had none, so on a reorder two blocks' *toolbar* DOM
      # nodes (and whichever click handler was bound to each) would swap
      # places even though each editor and wrapper stayed correctly
      # matched to its own block (confirmed via a live browser repro).
      # Both the toolbar and its wrapper must carry an id derived from the
      # block's own id so morphdom keys them the same way.
      other_block = insert(:block, type: :text, content: %{"text" => "Other block"})
      assigns = %{block: block, other_block: other_block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        <.content_block block={@other_block} mode={:edit} active={false} />
        """)

      assert html =~ ~s(id="editor-wrapper-edit-#{block.id}")
      assert html =~ ~s(id="tiptap-toolbar-edit-#{block.id}")
      assert html =~ ~s(id="editor-wrapper-edit-#{other_block.id}")
      assert html =~ ~s(id="tiptap-toolbar-edit-#{other_block.id}")
    end

    test "renders text block in :play mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "tiptap-play-#{block.id}"
      assert html =~ "Some amazing text content"
      refute html =~ "ring-primary"
      assert html =~ "mb-10"
    end

    test "renders text block in :review mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} />
        """)

      assert html =~ "tiptap-review-#{block.id}"
      assert html =~ "Some amazing text content"
      refute html =~ "ring-primary"
      assert html =~ "mb-10"
    end

    test "renders text block in :preview mode as read-only", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:preview} active={false} />
        """)

      assert html =~ "tiptap-preview-#{block.id}"
      assert html =~ "Some amazing text content"
      assert html =~ ~s(data-readonly="true")
      assert html =~ "cursor-default"
      refute html =~ "ring-primary"
    end
  end

  describe "content_block/1 :image" do
    setup do
      block =
        insert(:block,
          type: :image,
          content: %{"url" => "http://test.com/img.png", "alt" => "Test Image"}
        )

      empty_block = insert(:block, type: :image, content: %{})
      %{block: block, empty_block: empty_block}
    end

    test "renders image cleanly in :play mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "test.com/img.png"
      assert html =~ "Test Image"
      refute html =~ "ring-1"
    end

    test "renders image with edit borders in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={false} />
        """)

      assert html =~ "test.com/img.png"
      assert html =~ "border-base-300"
      assert html =~ "hover:border-primary/50"
    end

    test "renders placeholder if url is missing in :review mode", %{empty_block: empty_block} do
      assigns = %{empty_block: empty_block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@empty_block} mode={:review} />
        """)

      assert html =~ "Image not uploaded yet"
      assert html =~ "hero-photo"
    end
  end

  describe "content_block/1 :video" do
    setup do
      block =
        insert(:block,
          type: :video,
          content: %{"url" => "http://test.com/vid.mp4", "controls" => true}
        )

      empty_block = insert(:block, type: :video, content: %{})
      %{block: block, empty_block: empty_block}
    end

    test "renders video player in :play mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "test.com/vid.mp4"
      assert html =~ "<video"
      refute html =~ "ring-1"
    end

    test "renders video with edit borders in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "test.com/vid.mp4"
      assert html =~ "border-primary"
      assert html =~ "border-2"
    end

    test "renders placeholder if url is missing in :review mode", %{empty_block: empty_block} do
      assigns = %{empty_block: empty_block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@empty_block} mode={:review} />
        """)

      assert html =~ "Video not uploaded yet"
      assert html =~ "hero-video-camera"
    end
  end

  describe "content_block/1 :attachment" do
    setup do
      block =
        insert(:block,
          type: :attachment,
          content: %{
            "description" => %{"text" => "Study materials"},
            "files" => [%{"name" => "CheatSheet.pdf", "url" => "http://test.com/file.pdf"}]
          }
        )

      %{block: block}
    end

    test "renders files list in :play mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "Study materials"
      assert html =~ "CheatSheet.pdf"
      assert html =~ "test.com/file.pdf"
      refute html =~ "ring-1"
    end

    test "renders with edit borders in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "CheatSheet.pdf"
      assert html =~ "border-primary"
      assert html =~ "border-2"
    end

    test "renders files in :review mode without edit borders", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} />
        """)

      assert html =~ "CheatSheet.pdf"
      refute html =~ "ring-primary"
      assert html =~ "mb-10"
    end
  end

  describe "content_block/1 :code" do
    setup do
      block =
        insert(:block,
          type: :code,
          content: %{
            "language" => "python",
            "initial_code" => "def main():\n  print(\"Hello\")\nend"
          }
        )

      %{block: block}
    end

    test "renders code snippet cleanly in :play mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "python"
      assert html =~ "def main()"
      refute html =~ "ring-1"
      assert html =~ "mb-10"
    end

    test "renders code block with borders in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "python"
      assert html =~ "border-primary"
      assert html =~ "border-2"
    end

    test "renders code block cleanly in :review mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} />
        """)

      assert html =~ "def main():"
      refute html =~ "ring-primary"
      assert html =~ "mb-10"
    end

    test "passes the character catalog through to its editor, like :text blocks do", %{
      block: block
    } do
      # Regression test: the toolbar's "Insert dialogue" speaker picker
      # reads `data-characters` on the block's own TiptapEditor element
      # (see `Hooks.TiptapEditor` in assets/js/app.js). Only `render_text`
      # ever received `@characters` from `content_block/1`, so every other
      # block type's dialogue picker silently rendered with an empty
      # character list.
      characters = [%{id: "c1", name: "Alice", avatarUrl: nil, color: "#ef4444"}]
      assigns = %{block: block, characters: characters}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} characters={@characters} />
        """)

      escaped =
        Jason.encode!(characters) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "data-characters=\"#{escaped}\""
    end
  end

  describe "content_block/1 :code (sql)" do
    setup do
      sql_block_query =
        insert(:block,
          type: :code,
          content: %{
            "language" => "sql",
            "initial_code" => "SELECT * FROM users;",
            "body" => %{
              "type" => "doc",
              "content" => [
                %{
                  "type" => "paragraph",
                  "content" => [%{"type" => "text", "text" => "Find all users"}]
                }
              ]
            },
            "evaluation_mode" => "query_result",
            "setup_sql" => "CREATE TABLE users (id INT);",
            "solution_code" => "SELECT * FROM users;"
          }
        )

      sql_block_state =
        insert(:block,
          type: :code,
          content: %{
            "language" => "sql",
            "initial_code" => "UPDATE users SET active = true;",
            "body" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
            "evaluation_mode" => "state_verification",
            "setup_sql" => "CREATE TABLE users (id INT, active BOOL);",
            "check_sql" =>
              "SELECT CASE WHEN count(*) = 0 THEN 'OK' ELSE 'Err' END FROM users WHERE NOT active;"
          }
        )

      %{sql_block_query: sql_block_query, sql_block_state: sql_block_state}
    end

    test "renders sql block in :play mode with SQL code editor and run controls", %{
      sql_block_query: block
    } do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "sql"
      assert html =~ "SELECT * FROM users;"
      assert html =~ ~s(data-language="sql")
      assert html =~ ~s(phx-click="run_code")
      assert html =~ ~s(phx-value-block_id="#{block.id}")
      assert html =~ "Run"
      assert html =~ "Submit"
    end

    test "renders sql block sandbox configuration in :edit mode for query_result", %{
      sql_block_query: block
    } do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.block_editor block={@block} />
        """)

      assert html =~ "Sandbox Configuration"
      assert html =~ "Setup SQL creates the schema and seeds the data."
      assert html =~ "Reference Solution SQL"
      assert html =~ ~s(id="setup-sql-editor-#{block.id}")
      assert html =~ ~s(id="solution-sql-editor-#{block.id}")
      assert html =~ "CREATE TABLE users (id INT);"
      assert html =~ "SELECT * FROM users;"
      refute html =~ ~s(id="sql-editor-tabs-#{block.id}-query_result-tab-check")
      refute html =~ "Test Cases"
    end

    test "renders sql block sandbox configuration in :edit mode for state_verification", %{
      sql_block_state: block
    } do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.block_editor block={@block} />
        """)

      assert html =~ "Sandbox Configuration"
      assert html =~ "Setup SQL creates the schema and seeds the data."
      assert html =~ "Verification SQL must return"
      assert html =~ ~s(id="setup-sql-editor-#{block.id}")
      assert html =~ ~s(id="check-sql-editor-#{block.id}")

      assert html =~
               ~s(aria-controls="sql-editor-tabs-#{block.id}-state_verification-panel-check")

      assert html =~ "CREATE TABLE users (id INT, active BOOL);"
      refute html =~ "Test Cases"
    end

    test "renders execution results table in :play mode when results are present in draft", %{
      sql_block_query: block
    } do
      draft = %{
        "execution_results" => [
          %{
            "status" => "accepted",
            "stdout" => "Query result matches",
            "stderr" => "",
            "time" => 0.05,
            "is_hidden" => false
          }
        ]
      }

      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.query(".badge-success")
             |> LazyHTML.text()
             |> String.trim() == "Accepted"

      assert html =~ "0.05s"
    end
  end

  describe "content_block/1 :quiz_question (single choice)" do
    setup do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "single",
            "body" => %{"text" => "Pick one"},
            "options" => [
              %{"id" => "o1", "text" => "Correct Opt", "is_correct" => true},
              %{"id" => "o2", "text" => "Wrong Opt", "is_correct" => false}
            ]
          }
        )

      %{block: block}
    end

    test "renders in :edit mode with disabled inputs and edit styles", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "Pick one"
      assert html =~ "radio"
      assert html =~ " disabled"
      assert html =~ "border-primary"
      assert html =~ "tiptap-player-opt-#{block.id}-o1"
      assert html =~ "phx-hook=\"TiptapEditor\""
      assert html =~ "data-readonly=\"true\""
    end

    test "passes the character catalog through to its body editor, like :text blocks do", %{
      block: block
    } do
      characters = [%{id: "c1", name: "Alice", avatarUrl: nil, color: "#ef4444"}]
      assigns = %{block: block, characters: characters}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} characters={@characters} />
        """)

      escaped =
        Jason.encode!(characters) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "data-characters=\"#{escaped}\""
    end

    test "renders active inputs and preserves student answers in :play mode", %{block: block} do
      assigns = %{block: block, answers: %{block.id => "o1"}}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} />
        """)

      assert html =~ "radio"
      assert html =~ "checked"
      refute html =~ ~r/ disabled(?!:)/
      assert html =~ "tiptap-player-opt-#{block.id}-o1"
    end

    test "renders read-only results with feedback in :review mode", %{block: block} do
      sub = %{score: 0, content: %{"selected_choices" => ["o2"]}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} />
        """)

      assert html =~ " disabled"
      assert html =~ "bg-error/10"
      assert html =~ "border-success"
    end

    test "renders in :preview mode with disabled inputs and pointer-events-none", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:preview} />
        """)

      assert html =~ "Pick one"
      assert html =~ " disabled"
      assert html =~ "pointer-events-none"
      assert html =~ "cursor-default"
    end
  end

  describe "content_block/1 :quiz_question (multiple choice)" do
    setup do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "multiple",
            "body" => %{"text" => "Pick many"},
            "options" => [
              %{"id" => "o1", "text" => "Opt A", "is_correct" => true},
              %{"id" => "o2", "text" => "Opt B", "is_correct" => true}
            ]
          }
        )

      %{block: block}
    end

    test "renders in :edit mode with disabled checkboxes", %{block: block} do
      assigns = %{block: block}
      html = rendered_to_string(~H"<.content_block block={@block} mode={:edit} active={false} />")
      assert html =~ "Pick many"
      assert html =~ "checkbox"
      assert html =~ " disabled"
      assert html =~ "pointer-events-none"
    end

    test "renders active checkboxes with multiple selections in :play mode", %{block: block} do
      assigns = %{block: block, answers: %{block.id => ["o1", "o2"]}}

      html =
        rendered_to_string(~H"<.content_block block={@block} mode={:play} answers={@answers} />")

      assert html =~ "checkbox"
      refute html =~ " disabled"
    end

    test "renders read-only results in :review mode", %{block: block} do
      sub = %{score: 50, content: %{"selected_choices" => ["o1"]}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(
          ~H"<.content_block block={@block} mode={:review} submission={@submission} />"
        )

      assert html =~ " disabled"
      assert html =~ "bg-success/10"
      assert html =~ "border-success"
    end
  end

  describe "content_block/1 per-student answer shuffling" do
    setup do
      opts = [
        %{"id" => "o1", "text" => "A"},
        %{"id" => "o2", "text" => "B"},
        %{"id" => "o3", "text" => "C"}
      ]

      block =
        insert(:block,
          type: :quiz_question,
          content: %{"question_type" => "multiple", "body" => %{}, "options" => opts}
        )

      %{block: block, opts: opts}
    end

    defp rendered_option_order(html) do
      Regex.scan(~r/value="(o\d)"/, html) |> Enum.map(&Enum.at(&1, 1))
    end

    test "renders options in the order predicted by the shuffle seed for a given user", %{
      block: block,
      opts: opts
    } do
      expected_order =
        Enum.sort_by(opts, fn opt -> :erlang.phash2({block.id, "user-a", opt["id"]}) end)
        |> Enum.map(& &1["id"])

      assigns = %{block: block, user_id: "user-a"}

      html =
        rendered_to_string(~H"<.content_block block={@block} mode={:play} user_id={@user_id} />")

      assert rendered_option_order(html) == expected_order
    end

    test "option order is stable across renders for the same block and user", %{block: block} do
      assigns = %{block: block, user_id: "user-a"}

      html1 =
        rendered_to_string(~H"<.content_block block={@block} mode={:play} user_id={@user_id} />")

      html2 =
        rendered_to_string(~H"<.content_block block={@block} mode={:play} user_id={@user_id} />")

      assert rendered_option_order(html1) == rendered_option_order(html2)
    end

    test "option order can differ between students for the same block", %{block: block} do
      orders =
        for i <- 1..10 do
          assigns = %{block: block, user_id: "user-#{i}"}

          rendered_to_string(
            ~H"<.content_block block={@block} mode={:play} user_id={@user_id} />"
          )
          |> rendered_option_order()
        end

      # With 10 different students and only 6 possible permutations of 3 options, at
      # least two distinct orders should show up – a single shared order for everyone
      # would mean the per-student seed isn't actually affecting the shuffle.
      assert orders |> Enum.uniq() |> length() > 1
    end

    test "renders a deterministic order even when no user_id is given (editor context)", %{
      block: block,
      opts: opts
    } do
      expected_order =
        Enum.sort_by(opts, fn opt -> :erlang.phash2({block.id, nil, opt["id"]}) end)
        |> Enum.map(& &1["id"])

      assigns = %{block: block}
      html = rendered_to_string(~H"<.content_block block={@block} mode={:edit} />")

      assert rendered_option_order(html) == expected_order
    end
  end

  describe "content_block/1 :quiz_question (open / essay)" do
    setup do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "open",
            "body" => %{"text" => "Write your thoughts"}
          }
        )

      %{block: block}
    end

    test "renders disabled textarea in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "<textarea"
      assert html =~ "Write your thoughts"
      assert html =~ " disabled"
    end

    test "renders active textarea with typing state in :play mode", %{block: block} do
      assigns = %{block: block, answers: %{block.id => "My cool essay"}}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} />
        """)

      assert html =~ "<textarea"
      assert html =~ "My cool essay"
      refute html =~ ~r/ disabled(?!:)/
    end

    test "renders the student essay as text in :review mode", %{block: block} do
      sub = %{content: %{"text_answer" => "Student submitted text"}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} />
        """)

      document = LazyHTML.from_fragment(html)
      answer = LazyHTML.query(document, "p#open-answer-#{block.id}")

      assert answer |> LazyHTML.text() |> String.trim() == "Student submitted text"
      assert document |> LazyHTML.query("textarea[name=answer]") |> LazyHTML.tag() == []
    end
  end

  describe "content_block/1 :quiz_question (open) with answer_type: rich_text" do
    setup do
      block_plain =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "open",
            "answer_type" => "plain_text",
            "body" => %{
              "type" => "doc",
              "content" => [
                %{
                  "type" => "paragraph",
                  "content" => [%{"type" => "text", "text" => "Write your thoughts"}]
                }
              ]
            }
          }
        )

      block_rich =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "open",
            "answer_type" => "rich_text",
            "body" => %{
              "type" => "doc",
              "content" => [
                %{
                  "type" => "paragraph",
                  "content" => [%{"type" => "text", "text" => "Write your rich answer"}]
                }
              ]
            }
          }
        )

      %{block_plain: block_plain, block_rich: block_rich}
    end

    test "renders textarea for plain_text answer_type in :play mode", %{block_plain: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "<textarea"
      assert html =~ ~s(name="answer")
      assert html =~ ~s(phx-change="save_draft")
      refute html =~ "tiptap-open-answer"
      refute html =~ ~s(data-context="player")
    end

    test "renders Tiptap editor div for rich_text answer_type in :play mode", %{block_rich: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      refute html =~ "<textarea"
      assert html =~ ~s(id="tiptap-open-answer-play-#{block.id}-static")
      assert html =~ ~s(phx-hook="TiptapEditor")
      assert html =~ ~s(data-readonly="false")
      assert html =~ ~s(data-input-id="open-answer-#{block.id}")
      assert html =~ "<input"
      assert html =~ ~s(type="hidden")
      assert html =~ ~s(name="answer")
      assert html =~ ~s(id="open-answer-#{block.id}")
    end

    test "renders read-only Tiptap for rich_text in :review mode", %{block_rich: block} do
      tipmap = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Student answer"}]}
        ]
      }

      sub = %{content: %{"rich_answer" => tipmap}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} />
        """)

      assert html =~ ~s(data-readonly="true")
      assert html =~ "opacity-70"
      assert html =~ "cursor-not-allowed"

      escaped =
        Jason.encode!(tipmap) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "data-content=\"#{escaped}\""
      refute html =~ "<textarea"
    end

    test "renders disabled Tiptap for rich_text in :edit mode", %{block_rich: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ ~s(data-readonly="true")
      assert html =~ "opacity-70"
      refute html =~ "<textarea"
    end

    test "encodes Map answer_content to JSON in hidden input for rich_text", %{block_rich: block} do
      tipmap = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Test"}]}
        ]
      }

      assigns = %{block: block, answers: %{block.id => tipmap}}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} />
        """)

      escaped =
        Jason.encode!(tipmap) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "value=\"#{escaped}\""
    end

    test "handles string JSON answer_content by decoding for rich_text", %{block_rich: block} do
      tipmap = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "JSON string"}]}
        ]
      }

      json_str = Jason.encode!(tipmap)
      assigns = %{block: block, answers: %{block.id => json_str}}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} />
        """)

      escaped = json_str |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      assert html =~ "data-content=\"#{escaped}\""
    end

    test "handles plain string answer_content by wrapping in paragraph for rich_text", %{
      block_rich: block
    } do
      assigns = %{block: block, answers: %{block.id => "Plain text answer"}}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} />
        """)

      expected =
        Jason.encode!(%{
          "type" => "doc",
          "content" => [
            %{
              "type" => "paragraph",
              "content" => [%{"type" => "text", "text" => "Plain text answer"}]
            }
          ]
        })

      escaped = expected |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      assert html =~ "data-content=\"#{escaped}\""
    end

    test "handles nil/empty answer_content with empty paragraph for rich_text", %{
      block_rich: block
    } do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      expected = Jason.encode!(%{"type" => "doc", "content" => [%{"type" => "paragraph"}]})
      escaped = expected |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      assert html =~ "data-content=\"#{escaped}\""
    end

    test "draft rich_answer (Map) is rendered in Tiptap for rich_text", %{block_rich: block} do
      tipmap = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Draft content"}]}
        ]
      }

      draft = %{"type" => :quiz_question, "rich_answer" => tipmap}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      escaped =
        Jason.encode!(tipmap) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "data-content=\"#{escaped}\""
      assert html =~ "value=\"#{escaped}\""
    end

    test "draft rich_answer (JSON string) is decoded and rendered for rich_text", %{
      block_rich: block
    } do
      tipmap = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "JSON draft"}]}
        ]
      }

      draft = %{"type" => :quiz_question, "rich_answer" => Jason.encode!(tipmap)}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      escaped =
        Jason.encode!(tipmap) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "data-content=\"#{escaped}\""
    end

    test "fallback to text_answer when rich_answer is nil for rich_text draft", %{
      block_rich: block
    } do
      draft = %{"type" => :quiz_question, "text_answer" => "Fallback text"}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      expected =
        Jason.encode!(%{
          "type" => "doc",
          "content" => [
            %{
              "type" => "paragraph",
              "content" => [%{"type" => "text", "text" => "Fallback text"}]
            }
          ]
        })

      escaped = expected |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      assert html =~ "data-content=\"#{escaped}\""
    end

    test "submission rich_answer takes priority over draft for rich_text", %{block_rich: block} do
      draft_tip = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Draft"}]}
        ]
      }

      sub_tip = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Submission"}]}
        ]
      }

      draft = %{"type" => :quiz_question, "rich_answer" => draft_tip}
      submission = %{content: %{"rich_answer" => sub_tip}}
      assigns = %{block: block, draft: draft, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} draft={@draft} submission={@submission} />
        """)

      escaped =
        Jason.encode!(sub_tip) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "data-content=\"#{escaped}\""
      assert html =~ "&quot;Submission&quot;"
      refute html =~ "&quot;Draft&quot;"
    end

    test "answers map takes priority over submission and draft for rich_text", %{
      block_rich: block
    } do
      draft_tip = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Draft"}]}
        ]
      }

      sub_tip = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Submission"}]}
        ]
      }

      answer_tip = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "Live answer"}]}
        ]
      }

      draft = %{"type" => :quiz_question, "rich_answer" => draft_tip}
      submission = %{content: %{"rich_answer" => sub_tip}}
      answers = %{block.id => answer_tip}
      assigns = %{block: block, draft: draft, submission: submission, answers: answers}

      html =
        rendered_to_string(~H"""
        <.content_block
          block={@block}
          mode={:play}
          draft={@draft}
          submission={@submission}
          answers={@answers}
        />
        """)

      escaped =
        Jason.encode!(answer_tip) |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      assert html =~ "data-content=\"#{escaped}\""
      assert html =~ "&quot;Live answer&quot;"
      refute html =~ "&quot;Draft&quot;"
      refute html =~ "&quot;Submission&quot;"
    end

    test "malformed JSON string in answer_content falls back to plain text paragraph for rich_text",
         %{block_rich: block} do
      assigns = %{block: block, answers: %{block.id => "{invalid json}"}}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} />
        """)

      expected =
        Jason.encode!(%{
          "type" => "doc",
          "content" => [
            %{
              "type" => "paragraph",
              "content" => [%{"type" => "text", "text" => "{invalid json}"}]
            }
          ]
        })

      escaped = expected |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      assert html =~ "data-content=\"#{escaped}\""
    end

    test "phx-change and debounce are present for rich_text in :play mode", %{block_rich: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ ~s(name="answer")
      assert html =~ ~s(phx-change="save_draft")
      assert html =~ ~s(phx-debounce="500")
      assert html =~ ~s(phx-value-block_id="#{block.id}")
    end

    test "no phx-change in :review mode for rich_text", %{block_rich: block} do
      tipmap = %{"type" => "doc", "content" => [%{"type" => "paragraph"}]}
      sub = %{content: %{"rich_answer" => tipmap}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} />
        """)

      refute html =~ ~s(phx-change="save_draft")
    end

    test "Tiptap toolbar is rendered for rich_text in :play mode", %{block_rich: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "fixed-toolbar"
      assert html =~ "data-action=\"bold\""
      assert html =~ "data-action=\"italic\""
    end

    test "renders new toolbar actions (justify, clear format, smart spacers) in edit mode", %{
      block_rich: block
    } do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "data-action=\"align-justify\""
      assert html =~ "data-action=\"clear-format\""
      assert html =~ "data-action=\"insert-before\""
      assert html =~ "data-action=\"insert-after\""

      assert html =~ "Justify"
      assert html =~ "Clear Formatting"
      assert html =~ "Insert paragraph above"
      assert html =~ "Insert paragraph below"
    end
  end

  describe "content_block/1 :quiz_question (exact_match / ctf)" do
    setup do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "exact_match",
            "body" => %{"text" => "Enter the flag"},
            "correct_answer" => "athena{123}"
          }
        )

      %{block: block}
    end

    test "renders disabled text input in :edit mode", %{block: block} do
      assigns = %{block: block}
      html = rendered_to_string(~H"<.content_block block={@block} mode={:edit} active={false} />")
      assert html =~ "<input"
      assert html =~ "type=\"text\""
      assert html =~ " disabled"
    end

    test "renders active text input with user value in :play mode", %{block: block} do
      assigns = %{block: block, answers: %{block.id => "athena{wrong}"}}

      html =
        rendered_to_string(~H"<.content_block block={@block} mode={:play} answers={@answers} />")

      assert html =~ "athena{wrong}"
      assert html =~ "type=\"text\""
      refute html =~ ~r/ disabled(?!:)/
    end

    test "renders disabled input with student answer and correct flag in :review mode", %{
      block: block
    } do
      sub = %{score: 0, content: %{"text_answer" => "athena{try_harder}"}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(
          ~H"<.content_block block={@block} mode={:review} submission={@submission} />"
        )

      assert html =~ "athena{try_harder}"
      assert html =~ " disabled"
      assert html =~ "Correct:"
      assert html =~ "athena{123}"
    end
  end

  describe "content_block/1 :quiz_question (matching)" do
    setup do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "matching",
            "body" => %{"text" => "Match the terms"},
            "pairs" => [
              %{"id" => "p1", "left" => "Alpha", "right" => "One"},
              %{"id" => "p2", "left" => "Beta", "right" => "Two"}
            ]
          }
        )

      %{block: block}
    end

    test "renders left/right editors in :edit mode without drag handles", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "Match the terms"
      assert html =~ "tiptap-pair-left-#{block.id}-p1"
      assert html =~ "tiptap-pair-left-#{block.id}-p2"
      assert html =~ "tiptap-pair-right-#{block.id}-p1"
      assert html =~ "tiptap-pair-right-#{block.id}-p2"
      refute html =~ "<select"
      refute html =~ "drag-handle"
      refute html =~ "phx-hook=\"Sortable\""
      refute html =~ "move_matching_answer_up"
      refute html =~ "move_matching_answer_down"
    end

    test "renders a draggable right column with grip handles and move arrows in :play mode", %{
      block: block
    } do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "id=\"matching-right-#{block.id}\""
      assert html =~ "phx-hook=\"Sortable\""
      assert html =~ ~s(data-event-name="reorder_matching_answer")
      assert html =~ ~s(data-block-id="#{block.id}")
      assert html =~ "drag-handle"
      assert html =~ ~s(data-id="p1")
      assert html =~ ~s(data-id="p2")
      assert html =~ "One"
      assert html =~ "Two"

      assert html =~ ~s(phx-click="move_matching_answer_up")
      assert html =~ ~s(phx-click="move_matching_answer_down")
      assert html =~ ~s(phx-value-block_id="#{block.id}")
      assert html =~ "-right-8"
    end

    test "restores the saved answer order in :play mode", %{block: block} do
      assigns = %{block: block, answers: %{block.id => ["p2", "p1"]}}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} />
        """)

      p1_pos = :binary.match(html, ~s(data-id="p1"))
      p2_pos = :binary.match(html, ~s(data-id="p2"))

      assert p2_pos < p1_pos
    end

    test "highlights the whole block red when the answer is wrong, without revealing the correct answer",
         %{block: block} do
      sub = %{score: 0, content: %{"matches" => ["p2", "p1"]}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(
          ~H"<.content_block block={@block} mode={:review} submission={@submission} />"
        )

      assert html =~ "bg-error/10"
      refute html =~ "bg-success/10"
      refute html =~ "Correct:"
    end

    test "highlights the whole block green when every pair is matched correctly", %{block: block} do
      sub = %{score: 100, content: %{"matches" => ["p1", "p2"]}}
      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(
          ~H"<.content_block block={@block} mode={:review} submission={@submission} />"
        )

      assert html =~ "bg-success/10"
      refute html =~ "bg-error/10"
      refute html =~ "Correct:"
    end

    test "renders a non-draggable right column in :preview mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:preview} />
        """)

      refute html =~ "<select"
      refute html =~ "drag-handle"
      refute html =~ "phx-hook=\"Sortable\""
      refute html =~ "move_matching_answer_up"
      refute html =~ "move_matching_answer_down"
    end
  end

  describe "content_block/1 :quiz_exam" do
    setup do
      block =
        insert(:block,
          type: :quiz_exam,
          content: %{
            "count" => 15,
            "time_limit" => 60
          }
        )

      %{block: block}
    end

    test "renders exam banner with borders in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "Assessment Session"
      assert html =~ "15 Questions"
      assert html =~ "60 Min"
      assert html =~ "border-primary"
      refute html =~ "Start Assessment"
    end

    test "renders start button in :play mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "Assessment Session"
      assert html =~ "Start Assessment"
      assert html =~ "hero-play-solid"
      refute html =~ "ring-primary"
    end

    test "renders read-only banner without start button in :review mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} />
        """)

      assert html =~ "Assessment Session"
      assert html =~ "15 Questions"
      refute html =~ "Start Assessment"
      refute html =~ "hero-play-solid"
      refute html =~ "ring-primary"
    end

    test "renders read-only banner without start button in :preview mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:preview} />
        """)

      assert html =~ "Assessment Session"
      assert html =~ "15 Questions"
      refute html =~ "Start Assessment"
      assert html =~ "cursor-default"
    end
  end

  describe "content_block/1 :ticket_exam" do
    setup do
      block =
        insert(:block,
          type: :ticket_exam,
          content: %{
            "slots" => [
              %{"id" => "1", "tags" => []},
              %{"id" => "2", "tags" => []},
              %{"id" => "3", "tags" => []}
            ],
            "time_limit" => 45
          }
        )

      %{block: block}
    end

    test "renders ticket exam banner with slots logic in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "Ticket Assessment"
      assert html =~ "3 Questions"
      assert html =~ "45 Min"
      assert html =~ "border-primary"
      refute html =~ "Start Assessment"
    end

    test "renders start button for ticket in :play mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "Ticket Assessment"
      assert html =~ "Start Assessment"
      assert html =~ "hero-play-solid"
      refute html =~ "ring-primary"
    end

    test "renders read-only banner without start button in :review mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} />
        """)

      assert html =~ "Ticket Assessment"
      assert html =~ "3 Questions"
      refute html =~ "Start Assessment"
      refute html =~ "hero-play-solid"
      refute html =~ "ring-primary"
    end
  end

  describe "content_block/1 :file_assignment" do
    setup do
      block =
        insert(:block,
          type: :file_assignment,
          content: %{
            "body" => %{"text" => "Please submit your project files."},
            "max_files" => 3
          }
        )

      %{block: block}
    end

    test "renders instruction banner and no upload button in :edit mode", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:edit} active={true} />
        """)

      assert html =~ "Student will be able to upload up to 3 file(s)"
      assert html =~ "Please submit your project files"
      assert html =~ "border-primary"
      refute html =~ "Select Files"
      refute html =~ "request_media_upload"
    end

    test "renders upload area and select button in :play mode (initial state)", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ "You can upload 3 more file(s)"
      assert html =~ "Select Files"
      assert html =~ "request_media_upload"
      assert html =~ "hero-cloud-arrow-up"
      refute html =~ "Maximum file limit reached"
      refute html =~ "remove_pending_file"
    end

    test "renders pending files and reduces remaining count in :play mode", %{block: block} do
      assigns = %{
        block: block,
        pending_file_urls: %{
          block.id => ["https://s3.aws/file1.pdf", "https://s3.aws/file2.pdf"]
        }
      }

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} pending_file_urls={@pending_file_urls} />
        """)

      assert html =~ "You can upload 1 more file(s)"
      assert html =~ "file1.pdf"
      assert html =~ "file2.pdf"
      assert html =~ "remove_pending_file"
      assert html =~ "hero-document-check"
    end

    test "hides upload area and shows limit reached message when max_files is met in :play mode",
         %{
           block: block
         } do
      assigns = %{
        block: block,
        pending_file_urls: %{
          block.id => [
            "https://s3.aws/f1.pdf",
            "https://s3.aws/f2.pdf",
            "https://s3.aws/f3.pdf"
          ]
        }
      }

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} pending_file_urls={@pending_file_urls} />
        """)

      assert html =~ "Maximum file limit reached."
      assert html =~ "hero-lock-closed"
      refute html =~ "You can upload"
      refute html =~ "Select Files"
    end

    test "renders submitted files in :review mode and hides upload controls", %{block: block} do
      sub = %{
        content: %{
          "file_urls" => ["https://s3.aws/submitted1.pdf", "https://s3.aws/submitted2.pdf"]
        }
      }

      assigns = %{block: block, submission: sub}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} />
        """)

      assert html =~ "submitted1.pdf"
      assert html =~ "submitted2.pdf"
      assert html =~ "hero-document-arrow-down"
      assert html =~ ~s(data-readonly="true")
      refute html =~ "Select Files"
      refute html =~ "Maximum file limit reached"
      refute html =~ "remove_pending_file"
    end

    test "renders in :preview mode as read-only without any interactive elements", %{block: block} do
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:preview} />
        """)

      assert html =~ ~s(data-readonly="true")
      assert html =~ "cursor-default"
      refute html =~ "Select Files"
      refute html =~ "request_media_upload"
    end
  end

  describe "content_block/1 draft fallback" do
    test "quiz_question (open) renders draft text when no submission or answers present" do
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})
      draft = %{"type" => :quiz_question, "text_answer" => "My saved draft"}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      assert html =~ "My saved draft"
      assert html =~ "<textarea"
    end

    test "quiz_question (exact_match) renders draft text when no submission or answers present" do
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "exact_match"})
      draft = %{"type" => :quiz_question, "text_answer" => "draft_flag{123}"}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      assert html =~ "draft_flag{123}"
      assert html =~ ~s(value="draft_flag{123}")
    end

    test "quiz_question (single) renders draft selected_choices when no submission or answers present" do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "single",
            "options" => [
              %{"id" => "opt1", "text" => "Option 1", "is_correct" => true},
              %{"id" => "opt2", "text" => "Option 2", "is_correct" => false}
            ]
          }
        )

      draft = %{"type" => :quiz_question, "selected_choices" => ["opt1"]}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      assert html =~ "Option 1"
      assert html =~ "Option 2"
      assert html =~ ~s(value="opt1" checked)
      refute html =~ ~s(value="opt2" checked)
    end

    test "quiz_question (multiple) renders draft selected_choices when no submission or answers present" do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "multiple",
            "options" => [
              %{"id" => "opt1", "text" => "Option A", "is_correct" => true},
              %{"id" => "opt2", "text" => "Option B", "is_correct" => true},
              %{"id" => "opt3", "text" => "Option C", "is_correct" => false}
            ]
          }
        )

      draft = %{"type" => :quiz_question, "selected_choices" => ["opt1", "opt2"]}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      assert html =~ "Option A"
      assert html =~ "Option B"
      assert html =~ "Option C"
      assert html =~ ~s(value="opt1" checked)
      assert html =~ ~s(value="opt2" checked)
      refute html =~ ~s(value="opt3" checked)
    end

    test "quiz_question (matching) renders draft matches when no submission or answers present" do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "matching",
            "pairs" => [
              %{"id" => "p1", "left" => "Alpha", "right" => "One"},
              %{"id" => "p2", "left" => "Beta", "right" => "Two"}
            ]
          }
        )

      draft = %{"type" => :quiz_question, "matches" => ["p2", "p1"]}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      p1_pos = :binary.match(html, ~s(data-id="p1"))
      p2_pos = :binary.match(html, ~s(data-id="p2"))

      assert p2_pos < p1_pos
    end

    test "quiz_question (matching) prioritizes submission over draft" do
      block =
        insert(:block,
          type: :quiz_question,
          content: %{
            "question_type" => "matching",
            "pairs" => [
              %{"id" => "p1", "left" => "Alpha", "right" => "One"},
              %{"id" => "p2", "left" => "Beta", "right" => "Two"}
            ]
          }
        )

      draft = %{"type" => :quiz_question, "matches" => ["p2", "p1"]}
      submission = %{content: %{"matches" => ["p1", "p2"]}}
      assigns = %{block: block, draft: draft, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} draft={@draft} />
        """)

      assert html =~ "bg-success/10"
      refute html =~ "bg-error/10"
    end

    test "quiz_question prioritizes submission over draft" do
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})
      draft = %{"type" => :quiz_question, "text_answer" => "Draft answer"}
      submission = %{content: %{"text_answer" => "Final submission"}}
      assigns = %{block: block, draft: draft, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} draft={@draft} />
        """)

      assert html =~ "Final submission"
      refute html =~ "Draft answer"
    end

    test "quiz_question prioritizes answers over draft" do
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})
      draft = %{"type" => :quiz_question, "text_answer" => "Draft answer"}
      answers = %{block.id => "Live answer"}
      assigns = %{block: block, draft: draft, answers: answers}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} draft={@draft} />
        """)

      assert html =~ "Live answer"
      refute html =~ "Draft answer"
    end

    test "code block renders draft code when no submission or answers present" do
      block =
        insert(:block,
          type: :code,
          content: %{"language" => "python", "initial_code" => "# template"}
        )

      draft = %{"type" => :code, "code" => "print(draft code)"}
      assigns = %{block: block, draft: draft}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} draft={@draft} />
        """)

      assert html =~ "print("
      assert html =~ "draft code"
    end

    test "code block prioritizes submission over draft" do
      block = insert(:block, type: :code, content: %{"language" => "python"})
      draft = %{"type" => :code, "code" => "# draft"}

      submission = %Athena.Learning.Submission{
        content: %{"code" => "# final submission", "type" => "code"},
        status: :graded,
        score: 100
      }

      assigns = %{block: block, draft: draft, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} draft={@draft} />
        """)

      assert html =~ "# final submission"
      refute html =~ "# draft"
    end

    test "code block prioritizes answers over draft" do
      block = insert(:block, type: :code, content: %{"language" => "python"})
      draft = %{"type" => :code, "code" => "# draft"}
      answers = %{block.id => %{"code" => "# live answer"}}
      assigns = %{block: block, draft: draft, answers: answers}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} answers={@answers} draft={@draft} />
        """)

      assert html =~ "# live answer"
      refute html =~ "# draft"
    end

    test "code block in :play mode prefers a fresh draft over the previous (already-graded) submission" do
      block = insert(:block, type: :code, content: %{"language" => "python"})
      draft = %{"type" => :code, "code" => "# new attempt"}

      submission = %Athena.Learning.Submission{
        content: %{"code" => "# old wrong attempt", "type" => "code"},
        status: :wrong_answer,
        score: 0
      }

      assigns = %{block: block, draft: draft, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} submission={@submission} draft={@draft} />
        """)

      assert html =~ "# new attempt"
      refute html =~ "# old wrong attempt"
    end

    test "quiz_question in :play mode prefers a fresh draft over the previous (already-graded) submission" do
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})
      draft = %{"type" => :quiz_question, "text_answer" => "New attempt"}
      submission = %{content: %{"text_answer" => "Old wrong attempt"}}
      assigns = %{block: block, draft: draft, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} submission={@submission} draft={@draft} />
        """)

      assert html =~ "New attempt"
      refute html =~ "Old wrong attempt"
    end

    test "file_assignment merges draft file_urls into pending_urls" do
      block = insert(:block, type: :file_assignment, content: %{"max_files" => 3})

      assigns = %{
        block: block,
        pending_file_urls: %{
          block.id => ["https://s3.aws/draft1.pdf", "https://s3.aws/pending1.pdf"]
        }
      }

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} pending_file_urls={@pending_file_urls} />
        """)

      assert html =~ "draft1.pdf"
      assert html =~ "pending1.pdf"
      assert html =~ "You can upload 1 more file(s)"
    end

    test "file_assignment shows draft files when no pending_urls present" do
      block = insert(:block, type: :file_assignment, content: %{"max_files" => 2})

      assigns = %{
        block: block,
        pending_file_urls: %{
          block.id => ["https://s3.aws/draft1.pdf", "https://s3.aws/draft2.pdf"]
        }
      }

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} pending_file_urls={@pending_file_urls} />
        """)

      assert html =~ "draft1.pdf"
      assert html =~ "draft2.pdf"
      assert html =~ "Maximum file limit reached"
    end

    test "file_assignment prioritizes submission over draft" do
      block = insert(:block, type: :file_assignment, content: %{"max_files" => 2})
      draft = %{"type" => :file_assignment, "file_urls" => ["https://s3.aws/draft.pdf"]}
      submission = %{content: %{"file_urls" => ["https://s3.aws/final.pdf"]}}
      assigns = %{block: block, draft: draft, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} draft={@draft} />
        """)

      assert html =~ "final.pdf"
      refute html =~ "draft.pdf"
    end

    test "quiz_question includes phx-change handler for save_draft in play mode" do
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ ~s(phx-change="save_draft")
      assert html =~ ~s(phx-debounce="500")
    end

    test "code block includes phx-change handler for save_draft in play mode" do
      block = insert(:block, type: :code, content: %{"language" => "python"})
      assigns = %{block: block}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} />
        """)

      assert html =~ ~s(phx-change="save_draft")
      assert html =~ ~s(phx-debounce="500")
    end

    test "quiz_question does not include phx-change in review mode" do
      block = insert(:block, type: :quiz_question, content: %{"question_type" => "open"})
      submission = %{content: %{"text_answer" => "answer"}}
      assigns = %{block: block, submission: submission}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@submission} />
        """)

      refute html =~ ~s(phx-change="save_draft")
    end
  end

  describe "content_block/1 :file_assignment UUID cleaning" do
    setup do
      block = insert(:block, type: :file_assignment, content: %{"max_files" => 2})
      %{block: block}
    end

    test "strips UUID from pending files display in :play mode", %{block: block} do
      pending = %{
        block.id => ["https://s3.aws/123e4567-e89b-12d3-a456-426614174000-homework.pdf"]
      }

      assigns = %{block: block, pending: pending}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:play} pending_file_urls={@pending} />
        """)

      assert html =~ "homework.pdf"

      assert html =~
               ~s(phx-value-url="https://s3.aws/123e4567-e89b-12d3-a456-426614174000-homework.pdf")

      refute html =~ ">123e4567-e89b-12d3-a456-426614174000-homework.pdf<"
    end

    test "strips UUID from submitted files display in :review mode", %{block: block} do
      sub = %{
        content: %{
          "file_urls" => ["https://s3.aws/987f6543-e21b-34c5-b678-556677889900-project.zip"]
        }
      }

      assigns = %{block: block, sub: sub}

      html =
        rendered_to_string(~H"""
        <.content_block block={@block} mode={:review} submission={@sub} />
        """)

      assert html =~ "project.zip"
      assert html =~ ~s(href="https://s3.aws/987f6543-e21b-34c5-b678-556677889900-project.zip")
      refute html =~ ">987f6543-e21b-34c5-b678-556677889900-project.zip<"
    end
  end
end
