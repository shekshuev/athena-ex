defmodule AthenaWeb.MessengerLive.GroupChatSettingsTest do
  use AthenaWeb.ConnCase, async: true

  import Athena.Factory
  import Phoenix.LiveViewTest

  alias Athena.{Learning, Messaging}

  test "an assigned instructor changes the group's chat mode while the chat is open" do
    teacher =
      insert(:account,
        role:
          insert(:role,
            permissions: ["cohorts.read", "cohorts.update"],
            policies: %{"cohorts.read" => ["own_only"], "cohorts.update" => ["own_only"]}
          )
      )

    student = insert(:account)
    cohort = insert(:cohort, owner_id: student.id)
    instructor = insert(:instructor, owner_id: teacher.id)
    insert(:cohort_instructor, cohort_id: cohort.id, instructor_id: instructor.id)
    {:ok, conversation} = Messaging.ensure_cohort_conversation(cohort)
    :ok = Messaging.add_cohort_participant(cohort.id, teacher.id)
    :ok = Messaging.add_cohort_participant(cohort.id, student.id)
    assert {:ok, history} = Messaging.post_message(student, conversation, %{"body" => "history"})

    {:ok, chat, _html} = live(signed_in(student), ~p"/messenger/#{conversation.id}")
    assert has_element?(chat, "#composer-#{conversation.id}")

    {:ok, settings, _html} = live(signed_in(teacher), ~p"/teaching/cohorts/#{cohort.id}")
    settings |> element("#open-chat-settings") |> render_click()
    assert has_element?(settings, "#group-chat-settings-form select")

    settings
    |> form("#group-chat-settings-form", chat: %{chat_mode: "instructors"})
    |> render_submit()

    assert has_element?(chat, "#group-message-restriction")
    refute has_element?(chat, "#composer-#{conversation.id}")
    assert has_element?(chat, "#msg-view-#{history.id}", "history")

    assert {:error, :group_messages_restricted} =
             Messaging.post_message(student, conversation, %{"body" => "blocked"})

    assert {:error, :group_messages_restricted} =
             Messaging.edit_message(student, history, %{"body" => "blocked edit"})

    assert {:ok, _} = Messaging.post_message(teacher, conversation, %{"body" => "announcement"})
    assert {:ok, direct} = Messaging.find_or_create_direct_conversation(student, teacher.id)
    assert {:ok, _} = Messaging.post_message(student, direct, %{"body" => "personal message"})

    assert {:ok, _} =
             Learning.update_cohort_chat_settings(teacher, cohort, %{chat_mode: :read_only})

    assert {:error, :group_messages_restricted} =
             Messaging.post_message(teacher, conversation, %{"body" => "blocked"})

    assert {:ok, _} =
             Learning.update_cohort_chat_settings(teacher, cohort, %{chat_mode: :participants})

    assert has_element?(chat, "#composer-#{conversation.id}")
  end

  test "team settings use team permissions and reject a crafted change from a viewer" do
    coach = insert(:account, role: insert(:role, permissions: ["teams.read", "teams.update"]))
    viewer = insert(:account, role: insert(:role, permissions: ["teams.read"]))
    team = insert(:cohort, type: :team, owner_id: coach.id)

    assert {:error, :forbidden} =
             Learning.update_cohort_chat_settings(viewer, team, %{chat_mode: :read_only})

    {:ok, overview, _html} = live(signed_in(viewer), ~p"/teaching/teams/#{team.id}")
    refute has_element?(overview, "#open-chat-settings")
    render_patch(overview, ~p"/teaching/teams/#{team.id}/settings/chat")
    refute has_element?(overview, "#group-chat-settings-form")

    {:ok, settings, _html} = live(signed_in(coach), ~p"/teaching/teams/#{team.id}/settings/chat")

    settings
    |> form("#group-chat-settings-form", chat: %{chat_mode: "read_only"})
    |> render_submit()

    assert {:ok, %{chat_mode: :read_only}} = Learning.get_cohort(coach, team.id)
  end

  defp signed_in(user), do: init_test_session(build_conn(), %{account_id: user.id})
end
