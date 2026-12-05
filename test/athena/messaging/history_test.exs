defmodule Athena.Messaging.HistoryTest do
  use Athena.DataCase, async: true

  import Athena.Factory
  alias Athena.Messaging

  test "keyset pages and target links preserve every message with equal timestamps" do
    user = insert(:account)
    recipient = insert(:account)
    {:ok, conversation} = Messaging.find_or_create_direct_conversation(user, recipient.id)
    timestamp = ~U[2026-01-01 00:00:00.000000Z]

    messages =
      for _ <- 1..120 do
        insert(:message, conversation: conversation, account_id: user.id, inserted_at: timestamp)
      end
      |> Enum.sort_by(& &1.id)

    {:ok, newest} = Messaging.message_page(user, conversation)
    {:ok, middle} = Messaging.message_page(user, conversation, before: hd(newest.messages))
    {:ok, oldest} = Messaging.message_page(user, conversation, before: hd(middle.messages))

    assert Enum.map(oldest.messages ++ middle.messages ++ newest.messages, & &1.id) ==
             Enum.map(messages, & &1.id)

    refute oldest.has_older?
    refute newest.has_newer?

    {:ok, forward} = Messaging.message_page(user, conversation, after: List.last(oldest.messages))
    assert Enum.map(forward.messages, & &1.id) == Enum.map(middle.messages, & &1.id)

    target = Enum.at(messages, 59)
    {:ok, around} = Messaging.message_page(user, conversation, around: target.id)
    assert Enum.at(around.messages, 20).id == target.id
    assert around.has_older? and around.has_newer?
    {:ok, through} = Messaging.list_messages_through(conversation, target.id)
    assert List.last(through).id == target.id

    outsider = insert(:account)
    assert {:error, :forbidden} = Messaging.message_page(outsider, conversation)
  end
end
