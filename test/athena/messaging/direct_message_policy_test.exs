defmodule Athena.Messaging.DirectMessagePolicyTest do
  use Athena.DataCase, async: true

  import Athena.Factory

  alias Athena.{Messaging, SystemSettings}

  test "learning and instructors modes scope search and posting to current assignments" do
    admin =
      insert(:account, role: insert(:role, permissions: ["settings.read", "settings.update"]))

    student = insert(:account)
    peer = insert(:account, login: "contact_peer")
    teacher = insert(:account, login: "contact_teacher")
    outsider = insert(:account, login: "contact_outsider")
    team = insert(:cohort, type: :team)
    insert(:cohort_membership, cohort_id: team.id, account_id: student.id)
    insert(:cohort_membership, cohort_id: team.id, account_id: peer.id)
    instructor = insert(:instructor, owner_id: teacher.id)
    assignment = insert(:cohort_instructor, cohort_id: team.id, instructor_id: instructor.id)

    assert SystemSettings.direct_message_mode() == :open
    {:ok, peer_chat} = Messaging.find_or_create_direct_conversation(student, peer.id)

    set_mode(admin, :learning)

    assert ids_of(Messaging.search_direct_message_contacts(student, "contact_")) == [
             peer.id,
             teacher.id
           ]

    assert {:error, :direct_messages_restricted} =
             Messaging.find_or_create_direct_conversation(student, outsider.id)

    assert {:ok, _} = Messaging.post_message(student, peer_chat, %{"body" => "hi"})
    {:ok, teacher_chat} = Messaging.find_or_create_direct_conversation(student, teacher.id)

    set_mode(admin, :instructors)
    assert ids_of(Messaging.search_direct_message_contacts(student, "contact_")) == [teacher.id]

    assert {:error, :direct_messages_restricted} =
             Messaging.post_message(student, peer_chat, %{"body" => "blocked"})

    assert {:ok, _} = Messaging.post_message(teacher, teacher_chat, %{"body" => "reply"})

    Repo.delete!(assignment)

    assert {:error, :direct_messages_restricted} =
             Messaging.post_message(student, teacher_chat, %{"body" => "blocked"})
  end

  defp set_mode(admin, mode) do
    assert {:ok, _} =
             SystemSettings.update(admin, :direct_message_mode, %{direct_message_mode: mode})
  end

  defp ids_of(accounts), do: Enum.map(accounts, & &1.id)
end
