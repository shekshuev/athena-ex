defmodule Athena.Messaging.DirectMessagePolicy do
  @moduledoc false

  import Ecto.Query

  alias Athena.{Identity, Learning, Repo, SystemSettings}

  def search(user, query, limit) do
    case SystemSettings.direct_message_mode() do
      :disabled ->
        []

      :open ->
        Identity.search_messageable_accounts(user, query, limit)

      mode ->
        Identity.search_messageable_accounts(
          user,
          query,
          limit,
          Learning.messaging_contact_ids(user.id, mode)
        )
    end
  end

  def allowed?(sender_id, recipient_id) do
    case SystemSettings.direct_message_mode() do
      :disabled ->
        false

      :open ->
        true

      mode ->
        Repo.exists?(
          from contact in subquery(Learning.messaging_contact_ids(sender_id, mode)),
            where: contact.account_id == ^recipient_id
        )
    end
  end
end
