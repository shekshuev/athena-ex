defmodule AthenaWeb.MessengerLive.HistoryTest do
  use AthenaWeb.ConnCase, async: true

  import Athena.Factory
  import Phoenix.LiveViewTest

  alias Athena.{Messaging, Repo}
  alias Athena.Messaging.Message

  setup do
    alice = insert(:account)
    bob = insert(:account)
    {:ok, conversation} = Messaging.find_or_create_direct_conversation(alice, bob.id)
    %{alice: alice, bob: bob, conversation: conversation}
  end

  test "older pages are reachable and the retained window stays bounded", ctx do
    messages = history(ctx, ctx.alice, 220)
    {:ok, view, _} = live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}")
    assert_message(view, List.last(messages))
    refute_message(view, hd(messages))

    for _ <- 1..4 do
      view |> element("#load-older-messages") |> render_click()
    end

    assert_message(view, hd(messages))
    refute_message(view, List.last(messages))
    refute has_element?(view, "#load-older-messages")
    assert has_element?(view, "#load-newer-messages")
    assert message_ids(view) == Enum.map(Enum.take(messages, 150), & &1.id)

    for _ <- 1..2 do
      view |> element("#load-newer-messages") |> render_click()
    end

    assert_message(view, List.last(messages))
    refute has_element?(view, "#load-newer-messages")
    assert message_ids(view) == Enum.map(Enum.take(messages, -150), & &1.id)
  end

  test "opens the first unread even when more than a page is unread", ctx do
    messages = history(ctx, ctx.bob, 130)
    {:ok, view, _} = live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}")
    assert_message(view, hd(messages))
    refute_message(view, List.last(messages))
    assert has_element?(view, "#read-divider")
    assert has_element?(view, ~s([data-scroll-target="read-divider"]))
    assert has_element?(view, "#load-newer-messages")
  end

  test "the unread divider returns in order when its message comes back into the window", ctx do
    messages = history(ctx, ctx.bob, 180)
    {:ok, view, _} = live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}")
    first_id = hd(messages).id

    for _ <- 1..3 do
      view |> element("#load-newer-messages") |> render_click()
    end

    refute has_element?(view, "#read-divider")
    refute_message(view, hd(messages))

    view |> element("#load-older-messages") |> render_click()

    assert ["read-divider", ^first_id | _] = thread_row_ids(view)
  end

  test "a read cursor opens the first unread with earlier context", ctx do
    messages = history(ctx, ctx.bob, 130)
    :ok = Messaging.mark_read_through(ctx.alice, ctx.conversation, Enum.at(messages, 39).id)
    {:ok, view, _} = live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}")
    assert_message(view, Enum.at(messages, 40))
    assert_message(view, Enum.at(messages, 20))
    refute_message(view, hd(messages))
    assert has_element?(view, "#read-divider")
  end

  test "a historical link has context in both directions and does not append across a gap", ctx do
    messages = history(ctx, ctx.alice, 130)
    target = Enum.at(messages, 50)

    {:ok, view, _} =
      live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}?message=#{target.id}")

    assert_message(view, target)
    assert has_element?(view, ~s([data-scroll-target="msg-view-#{target.id}"]))
    assert has_element?(view, "#load-older-messages")
    assert has_element?(view, "#load-newer-messages")

    assert {:ok, incoming} =
             Messaging.post_message(ctx.bob, ctx.conversation, %{"body" => "new at the tail"})

    conversation_id = ctx.conversation.id

    assert_push_event(view, "thread_new_message", %{conversation_id: ^conversation_id, own: false})

    refute_message(view, incoming)
    assert_message(view, target)

    view |> element("[data-jump-latest]") |> render_click()
    assert_message(view, incoming)
    refute_message(view, target)
    refute has_element?(view, "#load-newer-messages")
    assert_push_event(view, "scroll_thread", %{to: "bottom"})
  end

  test "new messages at the tail delegate scrolling to the viewport", ctx do
    {:ok, view, _} = live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}")
    assert_push_event(view, "scroll_thread", %{to: "bottom"})

    assert {:ok, incoming} =
             Messaging.post_message(ctx.bob, ctx.conversation, %{"body" => "incoming"})

    assert_message(view, incoming)
    message_id = incoming.id
    assert_push_event(view, "thread_new_message", %{own: false, message_id: ^message_id})
    refute_push_event(view, "scroll_thread", %{})
  end

  test "old message edits never insert unrelated rows into the active window", ctx do
    messages = history(ctx, ctx.alice, 80)
    {:ok, view, _} = live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}")
    old = hd(messages)
    assert {:ok, _} = Messaging.edit_message(ctx.alice, old, %{"body" => "edited old message"})
    refute_message(view, old)
    assert message_count(view) == 50
  end

  test "scrolling away freezes the window until the reader jumps to latest", ctx do
    messages = history(ctx, ctx.alice, 160)
    {:ok, view, _} = live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}")

    view
    |> element("#thread-#{ctx.conversation.id}")
    |> render_hook("thread_position", %{
      "conversation_id" => ctx.conversation.id,
      "at_bottom" => false
    })

    for i <- 1..3 do
      assert {:ok, incoming} =
               Messaging.post_message(ctx.bob, ctx.conversation, %{"body" => "incoming #{i}"})

      refute_message(view, incoming)
    end

    assert message_count(view) == 50
    assert_message(view, Enum.at(messages, 110))
    assert_message(view, List.last(messages))
    view |> element("[data-jump-latest]") |> render_click()
    assert has_element?(view, "#messages-#{ctx.conversation.id}", "incoming 3")
  end

  test "a different conversation's message cannot be reached through a forged link", ctx do
    outsider = insert(:account)
    {:ok, other} = Messaging.find_or_create_direct_conversation(ctx.bob, outsider.id)
    {:ok, secret} = Messaging.post_message(ctx.bob, other, %{"body" => "secret"})

    {:ok, view, _} =
      live(signed_in(ctx.alice), ~p"/messenger/#{ctx.conversation.id}?message=#{secret.id}")

    refute_message(view, secret)
  end

  defp history(ctx, author, count) do
    base = ~U[2026-01-01 00:00:00.000000Z]

    rows =
      for i <- 1..count do
        timestamp = DateTime.add(base, i, :second)

        %{
          conversation_id: ctx.conversation.id,
          account_id: author.id,
          kind: :text,
          body: "history #{i}",
          inserted_at: timestamp,
          updated_at: timestamp
        }
      end

    {^count, messages} = Repo.insert_all(Message, rows, returning: true)
    Enum.sort_by(messages, & &1.inserted_at, DateTime)
  end

  defp message_count(view), do: view |> message_ids() |> length()
  defp message_ids(view), do: Enum.reject(thread_row_ids(view), &(&1 == "read-divider"))

  defp thread_row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("[data-message-id]")
    |> LazyHTML.attribute("data-message-id")
  end

  defp assert_message(view, message), do: assert(has_element?(view, "#msg-view-#{message.id}"))
  defp refute_message(view, message), do: refute(has_element?(view, "#msg-view-#{message.id}"))
  defp signed_in(user), do: init_test_session(build_conn(), %{account_id: user.id})
end
