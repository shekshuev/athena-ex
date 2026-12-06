defmodule AthenaWeb.MessengerLive.AccessTest do
  use AthenaWeb.ConnCase, async: true

  import Athena.Factory
  import Phoenix.LiveViewTest

  alias Athena.{Learning, Messaging, SystemSettings}

  setup do
    admin =
      insert(:account,
        role:
          insert(:role,
            permissions: [
              "settings.read",
              "settings.update",
              "cohorts.update",
              "cohorts.delete",
              "teams.update",
              "instructors.delete"
            ]
          )
      )

    %{admin: admin, student: insert(:account), peer: insert(:account, login: "contact_peer")}
  end

  for type <- [:academic, :team] do
    @cohort_type type
    test "#{type} membership changes update both open chats and contact searches", ctx do
      cohort = insert(:cohort, type: @cohort_type)
      insert(:cohort_membership, cohort_id: cohort.id, account_id: ctx.student.id)
      {:ok, conversation} = Messaging.find_or_create_direct_conversation(ctx.student, ctx.peer.id)
      set_mode(ctx.admin, :learning)

      {:ok, chat, _} = live(signed_in(ctx.student), ~p"/messenger/#{conversation.id}")
      {:ok, search, _} = live(signed_in(ctx.student), ~p"/messenger/new")
      search |> form("#messenger-contact-search", query: "contact_") |> render_change()
      assert_restricted(chat, conversation)
      refute has_contact?(search, ctx.peer)

      assert {:ok, membership} = Learning.add_student_to_cohort(ctx.admin, cohort.id, ctx.peer.id)
      assert has_element?(chat, "#composer-#{conversation.id}")
      refute has_element?(chat, "#direct-message-restriction")
      assert has_contact?(search, ctx.peer)

      assert {:ok, _} = Learning.remove_student_from_cohort(ctx.admin, membership)
      assert_restricted(chat, conversation)
      refute has_contact?(search, ctx.peer)

      assert {:error, :direct_messages_restricted} =
               Messaging.post_message(ctx.student, conversation, %{"body" => "blocked"})

      assert {:ok, _} = Learning.add_student_to_cohort(ctx.admin, cohort.id, ctx.peer.id)
      assert has_element?(chat, "#composer-#{conversation.id}")
    end
  end

  test "instructor assignment changes refresh both participants and the search", ctx do
    cohort = insert(:cohort)
    insert(:cohort_membership, cohort_id: cohort.id, account_id: ctx.student.id)
    instructor = insert(:instructor, owner_id: ctx.peer.id)
    {:ok, conversation} = Messaging.find_or_create_direct_conversation(ctx.student, ctx.peer.id)
    set_mode(ctx.admin, :instructors)

    {:ok, student_chat, _} = live(signed_in(ctx.student), ~p"/messenger/#{conversation.id}")
    {:ok, teacher_chat, _} = live(signed_in(ctx.peer), ~p"/messenger/#{conversation.id}")
    {:ok, search, _} = live(signed_in(ctx.student), ~p"/messenger/new")
    search |> form("#messenger-contact-search", query: "contact_") |> render_change()
    assert_restricted(student_chat, conversation)
    assert_restricted(teacher_chat, conversation)
    refute has_contact?(search, ctx.peer)

    assert {:ok, assigned} =
             Learning.update_cohort(ctx.admin, cohort, %{"instructor_ids" => [instructor.id]})

    for chat <- [student_chat, teacher_chat],
        do: assert(has_element?(chat, "#composer-#{conversation.id}"))

    assert has_contact?(search, ctx.peer)

    assert {:ok, unassigned} =
             Learning.update_cohort(ctx.admin, assigned, %{"instructor_ids" => []})

    for chat <- [student_chat, teacher_chat], do: assert_restricted(chat, conversation)
    refute has_contact?(search, ctx.peer)

    assert {:ok, _} =
             Learning.update_cohort(ctx.admin, unassigned, %{"instructor_ids" => [instructor.id]})

    assert has_element?(student_chat, "#composer-#{conversation.id}")
    assert {:ok, _} = Learning.delete_instructor(ctx.admin, instructor)
    for chat <- [student_chat, teacher_chat], do: assert_restricted(chat, conversation)
    refute has_contact?(search, ctx.peer)
  end

  test "deleting a cohort revokes permissions in an already open direct chat", ctx do
    cohort = insert(:cohort)
    insert(:cohort_membership, cohort_id: cohort.id, account_id: ctx.student.id)
    insert(:cohort_membership, cohort_id: cohort.id, account_id: ctx.peer.id)
    set_mode(ctx.admin, :learning)
    {:ok, conversation} = Messaging.find_or_create_direct_conversation(ctx.student, ctx.peer.id)
    {:ok, chat, _} = live(signed_in(ctx.student), ~p"/messenger/#{conversation.id}")
    assert has_element?(chat, "#composer-#{conversation.id}")

    assert {:ok, _} = Learning.delete_cohort(ctx.admin, cohort)
    assert_restricted(chat, conversation)
  end

  defp assert_restricted(chat, conversation) do
    assert has_element?(chat, "#direct-message-restriction", "administrator")
    refute has_element?(chat, "#composer-#{conversation.id}")
  end

  defp has_contact?(view, account),
    do: has_element?(view, ~s(#new-dm button[phx-value-account_id="#{account.id}"]))

  defp set_mode(admin, mode) do
    assert {:ok, _} =
             SystemSettings.update(admin, :direct_message_mode, %{direct_message_mode: mode})
  end

  defp signed_in(user), do: init_test_session(build_conn(), %{account_id: user.id})
end
