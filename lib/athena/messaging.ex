defmodule Athena.Messaging do
  @moduledoc """
  Public API for the Messaging context: direct (1:1) and cohort group text
  chat.
  """

  alias Athena.Messaging.{Conversations, DirectMessagePolicy, Messages}

  defdelegate list_conversations(user), to: Conversations
  defdelegate get_conversation(user, id), to: Conversations

  defdelegate search_direct_message_contacts(user, query, limit \\ 10),
    to: DirectMessagePolicy,
    as: :search

  defdelegate sending_allowed?(user, conversation), to: Conversations
  defdelegate find_or_create_direct_conversation(user, other_account_id), to: Conversations
  defdelegate mark_read(user, conversation), to: Conversations
  defdelegate mark_read_through(user, conversation, message_id), to: Conversations
  defdelegate read_by_all_at(user, conversation), to: Conversations
  defdelegate participant?(user, conversation), to: Conversations
  defdelegate get_last_read_at(user, conversation), to: Conversations
  defdelegate count_unread_conversations(user), to: Conversations
  defdelegate list_participant_accounts(conversation), to: Conversations
  defdelegate list_participant_accounts(user, conversation), to: Conversations

  # Cohort-lifecycle hook points, called from Athena.Learning.Cohorts.
  defdelegate ensure_cohort_conversation(cohort), to: Conversations
  defdelegate add_cohort_participant(cohort_id, account_id), to: Conversations
  defdelegate remove_cohort_participant(cohort_id, account_id), to: Conversations

  defdelegate can_download_attachment?(user, file_id), to: Messages
  defdelegate sent_attachment_file_ids(user), to: Messages
  defdelegate attachment_sources(user, file_ids), to: Messages
  defdelegate notify_attachment_deleted(file_id), to: Messages
  defdelegate live_attachment_file_ids(), to: Messages
  defdelegate file_attached?(file_id), to: Messages
  defdelegate message_page(user, conversation, opts \\ []), to: Messages
  defdelegate list_messages_through(conversation, id), to: Messages

  defdelegate get_message(id), to: Messages
  defdelegate list_messages(conversation, opts \\ []), to: Messages
  defdelegate post_message(user, conversation, attrs), to: Messages
  defdelegate edit_message(user, message, attrs \\ %{}), to: Messages
  defdelegate delete_message(user, message), to: Messages
end
