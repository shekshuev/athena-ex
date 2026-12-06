defmodule Athena.Identity.RecoveryCodesTest do
  use Athena.DataCase, async: true

  import Athena.Factory
  alias Athena.Identity
  alias Athena.Identity.{Account, RecoveryCodeSet}

  @ip {192, 0, 2, 20}
  @password "Password123!"
  @new_password "NewPassword123!"

  test "issuing recovery codes requires the current password and replaces existing codes and grants" do
    account = insert(:account)
    assert {:error, :invalid_credentials} = Identity.issue_recovery_codes(account, "wrong", @ip)
    refute Repo.get(RecoveryCodeSet, account.id)

    assert {:ok, [used, unused | _] = codes} =
             Identity.issue_recovery_codes(account, @password, @ip)

    assert length(Enum.uniq(codes)) == 8
    assert Enum.all?(codes, &Regex.match?(~r/^[A-Z2-7]{4}(?:-[A-Z2-7]{4}){3}$/, &1))

    stored = Repo.get!(RecoveryCodeSet, account.id).code_digests
    assert length(stored) == 8
    assert Enum.all?(stored, &(byte_size(&1) == 32))
    assert {:ok, token} = Identity.redeem_recovery_code(account.login, String.downcase(used), @ip)

    assert {:ok, [fresh | _]} = Identity.issue_recovery_codes(account, @password, @ip)

    assert {:error, :invalid_credentials} =
             Identity.redeem_recovery_code(account.login, unused, @ip)

    assert {:error, :invalid_credentials} = Identity.recover_password(token, @new_password)
    assert {:ok, _token} = Identity.redeem_recovery_code(account.login, fresh, @ip)
  end

  test "each code and password reset token is single-use, with unused codes retained" do
    account = insert(:account)
    assert {:ok, [used, unused | _]} = Identity.issue_recovery_codes(account, @password, @ip)
    assert {:ok, token} = Identity.redeem_recovery_code(account.login, used, @ip)

    assert {:error, :invalid_credentials} =
             Identity.redeem_recovery_code(account.login, used, @ip)

    assert {:error, %Ecto.Changeset{}} = Identity.recover_password(token, "weak")
    assert {:ok, updated} = Identity.recover_password(token, @new_password)
    assert updated.session_version == account.session_version + 1
    assert {:error, :invalid_credentials} = Identity.recover_password(token, @password)
    assert {:error, %Ecto.Changeset{}} = Identity.change_password(account, @password, @password)

    assert {:error, :not_found} =
             Identity.get_session_account(account.id, account.session_version, [])

    assert {:ok, %{id: id}} =
             Identity.get_session_account(account.id, updated.session_version, [])

    assert id == account.id
    assert {:ok, _token} = Identity.redeem_recovery_code(account.login, unused, @ip)
  end

  test "an expired reset token cannot change the password" do
    account = insert(:account)
    assert {:ok, [code | _]} = Identity.issue_recovery_codes(account, @password, @ip)
    assert {:ok, token} = Identity.redeem_recovery_code(account.login, code, @ip)

    from(s in RecoveryCodeSet, where: s.account_id == ^account.id)
    |> Repo.update_all(set: [reset_expires_at: DateTime.add(DateTime.utc_now(:second), -1)])

    assert {:error, :invalid_credentials} = Identity.recover_password(token, @new_password)
    assert Repo.get!(Account, account.id).session_version == account.session_version
  end

  test "admin privileges and blocks are checked again at both recovery steps" do
    account = insert(:account)
    admin = insert(:role, permissions: ["admin"])
    assert {:ok, [first, second | _]} = Identity.issue_recovery_codes(account, @password, @ip)
    assert {:ok, token} = Identity.redeem_recovery_code(account.login, first, @ip)

    promoted = account |> Ecto.Changeset.change(role_id: admin.id) |> Repo.update!()

    assert {:error, :invalid_credentials} =
             Identity.issue_recovery_codes(promoted, @password, @ip)

    assert {:error, :invalid_credentials} =
             Identity.redeem_recovery_code(account.login, second, @ip)

    assert {:error, :invalid_credentials} = Identity.recover_password(token, @new_password)

    promoted
    |> Ecto.Changeset.change(role_id: account.role_id, status: :blocked)
    |> Repo.update!()

    assert {:error, :invalid_credentials} =
             Identity.redeem_recovery_code(account.login, second, @ip)

    assert {:error, :invalid_credentials} = Identity.recover_password(token, @new_password)
  end

  test "password and recovery code attempts are throttled independently" do
    account = insert(:account)
    assert {:ok, [code | _]} = Identity.issue_recovery_codes(account, @password, @ip)

    for _ <- 1..3 do
      assert {:error, :invalid_credentials} = Identity.authenticate(account.login, "wrong", @ip)
    end

    assert {:error, {:rate_limited, _}} = Identity.authenticate(account.login, @password, @ip)
    assert {:ok, _} = Identity.redeem_recovery_code(account.login, code, @ip)

    other_ip = {192, 0, 2, 21}

    for _ <- 1..3 do
      assert {:error, :invalid_credentials} =
               Identity.redeem_recovery_code(account.login, "invalid", other_ip)
    end

    assert {:error, {:rate_limited, _}} =
             Identity.redeem_recovery_code(account.login, code, other_ip)

    assert {:ok, _} = Identity.authenticate(account.login, @password, other_ip)
  end
end
