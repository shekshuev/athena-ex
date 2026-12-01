defmodule AthenaWeb.MessengerLive.AttachmentsTest do
  use AthenaWeb.ConnCase, async: true

  use Oban.Testing, repo: Athena.Repo

  import Athena.Factory
  import Phoenix.LiveViewTest

  alias Athena.{Media, Messaging}
  alias Athena.Workers.DeleteMediaObject

  setup do
    alice = insert(:account)
    bob = insert(:account)
    outsider = insert(:account)
    {:ok, conversation} = Messaging.find_or_create_direct_conversation(alice, bob.id)

    %{alice: alice, bob: bob, outsider: outsider, conversation: conversation}
  end

  test "sends a private attachment and removes its file card after deletion from My Files", %{
    alice: alice,
    bob: bob,
    outsider: outsider,
    conversation: conversation
  } do
    {:ok, sender, _html} = live(signed_in(alice), ~p"/messenger/#{conversation.id}")
    composer = "#composer-#{conversation.id}"
    content = "hello from chat"

    upload =
      file_input(sender, composer, :chat_files, [
        %{name: "note.txt", content: content, type: "text/plain"}
      ])

    render_upload(upload, "note.txt")
    sender |> form(composer, %{"body" => ""}) |> render_submit()

    assert [%{body: "", attachments: [attachment]} = sent] = Messaging.list_messages(conversation)
    assert %{id: file_id, context: :chat, size: size, key: key, bucket: bucket} = attachment.file

    on_exit(fn -> ExAws.S3.delete_object(bucket, key) |> ExAws.request() end)

    assert size == byte_size(content)
    assert %{used: ^size} = Media.get_usage(alice.id, alice.role_id)
    assert %{used: 0} = Media.get_usage(bob.id, bob.role_id)
    assert {:error, :forbidden} = Media.download_url(outsider, key)
    assert {:ok, url} = Media.download_url(bob, key)
    assert {:ok, %{status: 200, body: ^content}} = Req.get(url)

    {:ok, receiver, _html} = live(signed_in(bob), ~p"/messenger/#{conversation.id}")
    assert has_element?(receiver, "#message-attachment-#{attachment.id} a", "note.txt")

    {:ok, files, _html} = live(signed_in(alice), ~p"/files?tab=chat")

    files
    |> element(~s(button[phx-click="delete_click"][phx-value-id="#{file_id}"]))
    |> render_click()

    files |> element("#delete-file-modal button", "Delete") |> render_click()

    assert is_nil(Media.get_file(file_id))
    assert {:error, :forbidden} = Media.download_url(bob, key)

    assert_storage_deletion_job(attachment.file)

    # A message payload sent by another process can reach the thread after the delete event.
    assert has_element?(receiver, "#message-attachment-#{attachment.id}", "Attachment deleted")
    send(receiver.pid, {:message_updated, sent})

    for view <- [sender, receiver] do
      refute has_element?(view, "#message-attachment-#{attachment.id} a")
      assert has_element?(view, "#message-attachment-#{attachment.id}", "Attachment deleted")
    end

    {:ok, reopened, _html} = live(signed_in(alice), ~p"/messenger/#{conversation.id}")
    refute has_element?(reopened, "#message-attachment-#{attachment.id} a")
    assert has_element?(reopened, "#message-attachment-#{attachment.id}", "Attachment deleted")
  end

  test "reuses a private personal file, exposes its message link and updates deleted attachments",
       %{
         alice: alice,
         bob: bob,
         outsider: outsider,
         conversation: conversation
       } do
    own =
      insert(:media_file, owner_id: alice.id, context: :personal, original_name: "reference.pdf")

    other = insert(:media_file, owner_id: bob.id, context: :personal)

    assert {:error, :invalid_attachment} =
             Messaging.post_message(alice, conversation, %{
               "body" => "x",
               "file_ids" => [other.id]
             })

    assert {:error, :forbidden} = Media.download_url(bob, own.key)

    {:ok, sender, _html} = live(signed_in(alice), ~p"/messenger/#{conversation.id}")
    composer = "#composer-#{conversation.id}"
    sender |> element(~s(#{composer} [phx-click="open_file_picker"])) |> render_click()
    assert has_element?(sender, ~s(button[phx-value-id="#{own.id}"]))
    refute has_element?(sender, ~s(button[phx-value-id="#{other.id}"]))
    sender |> element(~s(button[phx-value-id="#{own.id}"])) |> render_click()
    sender |> element(~s(button[phx-click="close_file_picker"])) |> render_click()
    sender |> form(composer, %{"body" => "reference"}) |> render_submit()

    assert [%{attachments: [%{file_id: id}]} = first] = Messaging.list_messages(conversation)
    assert id == own.id

    assert {:ok, second} =
             Messaging.post_message(alice, conversation, %{"body" => "", "file_ids" => [own.id]})

    assert {:ok, _url} = Media.download_url(bob, own.key)
    assert {:error, :forbidden} = Media.download_url(outsider, own.key)
    assert Media.get_usage(alice.id, alice.role_id).used == own.size

    {:ok, files_view, _html} = live(signed_in(alice), ~p"/files?tab=chat")
    message_path = ~p"/messenger/#{conversation.id}?message=#{second.id}"
    assert has_element?(files_view, ~s(a[href="#{message_path}"]), "Open message")

    {:ok, receiver, _html} = live(signed_in(bob), message_path)
    assert has_element?(receiver, ~s([data-scroll-target="msg-view-#{second.id}"]))

    assert {:ok, _} = Media.delete_file(own)
    assert {:error, :forbidden} = Media.download_url(bob, own.key)
    assert %{used: 0} = Media.get_usage(alice.id, alice.role_id)

    for message <- [first, second], attachment <- message.attachments do
      assert has_element?(receiver, "#message-attachment-#{attachment.id}", "Attachment deleted")
    end
  end

  test "deleting the last message using a chat upload removes it from My Files and queues S3 deletion",
       %{
         alice: alice,
         bob: bob,
         conversation: conversation
       } do
    upload =
      insert(:media_file,
        owner_id: alice.id,
        context: :chat,
        key: "chat/#{Ecto.UUID.generate()}/uploaded.txt",
        original_name: "uploaded.txt",
        size: 7
      )

    personal = insert(:media_file, owner_id: alice.id, context: :personal)
    assert {:ok, _} = ExAws.S3.put_object(upload.bucket, upload.key, "example") |> ExAws.request()
    on_exit(fn -> ExAws.S3.delete_object(upload.bucket, upload.key) |> ExAws.request() end)

    assert {:ok, first} =
             Messaging.post_message(alice, conversation, %{
               "body" => "",
               "file_ids" => [upload.id]
             })

    assert {:ok, second} =
             Messaging.post_message(alice, conversation, %{
               "body" => "",
               "file_ids" => [upload.id, personal.id]
             })

    {:ok, chat, _html} = live(signed_in(alice), ~p"/messenger/#{conversation.id}")
    {:ok, files, _html} = live(signed_in(alice), ~p"/files?tab=chat")

    delete_in_chat(chat, first)
    assert has_element?(files, "#files-#{upload.id}")
    refute_enqueued(worker: DeleteMediaObject)
    assert {:ok, _url} = Media.download_url(bob, upload.key)

    delete_in_chat(chat, second)
    refute has_element?(files, "#files-#{upload.id}")
    refute has_element?(files, "#files-#{personal.id}")
    assert is_nil(Media.get_file(upload.id))
    assert Media.get_usage(alice.id, alice.role_id).used == personal.size
    assert {:error, :forbidden} = Media.download_url(bob, upload.key)

    {:ok, library, _html} = live(signed_in(alice), ~p"/files")
    assert has_element?(library, "#files-#{personal.id}")

    assert_storage_deletion_job(upload)
  end

  defp delete_in_chat(view, message) do
    view
    |> element(~s(#msg-actions-#{message.id} button[phx-click="delete_message"]))
    |> render_click()
  end

  defp assert_storage_deletion_job(file) do
    assert_enqueued(
      worker: DeleteMediaObject,
      queue: :maintenance,
      args: %{bucket: file.bucket, key: file.key}
    )

    assert {:ok, _} = ExAws.S3.head_object(file.bucket, file.key) |> ExAws.request()
    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :maintenance)

    assert {:error, {:http_error, 404, _}} =
             ExAws.S3.head_object(file.bucket, file.key) |> ExAws.request()

    assert :ok = perform_job(DeleteMediaObject, %{bucket: file.bucket, key: file.key})
  end

  test "over-quota upload keeps the draft and creates no message", %{
    alice: alice,
    conversation: conversation
  } do
    insert(:media_quota, role_id: alice.role_id, limit_bytes: 3)
    {:ok, view, _html} = live(signed_in(alice), ~p"/messenger/#{conversation.id}")
    composer = "#composer-#{conversation.id}"

    upload =
      file_input(view, composer, :chat_files, [
        %{name: "large.txt", content: "four", type: "text/plain"}
      ])

    render_upload(upload, "large.txt")
    view |> form(composer, %{"body" => "keep this draft"}) |> render_submit()

    assert has_element?(view, "#{composer} textarea", "keep this draft")
    assert Messaging.list_messages(conversation) == []
    assert %{used: 0} = Media.get_usage(alice.id, alice.role_id)
  end

  defp signed_in(user), do: init_test_session(build_conn(), %{"account_id" => user.id})
end
