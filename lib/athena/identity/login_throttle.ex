defmodule Athena.Identity.LoginThrottle do
  @moduledoc false

  @cache :password_login_throttle
  @pair_ttl :timer.minutes(15)
  @window :timer.minutes(1)
  @ip_limit 300
  @login_limit 12

  def child_spec(_opts), do: Supervisor.child_spec({Cachex, name: @cache}, id: @cache)

  # Reserve before verifying the password so concurrent requests also count
  # towards the limits. Only successful authentication can reset the pair.
  @spec reserve(binary(), :inet.ip_address() | nil, integer()) ::
          :ok | {:error, {:rate_limited, pos_integer()}}
  def reserve(login, ip, now \\ System.monotonic_time(:millisecond)) do
    reserve_for(:password, login, ip, now)
  end

  @spec reserve_recovery(:personal | :admin, binary(), :inet.ip_address()) ::
          :ok | {:error, {:rate_limited, pos_integer()}}
  def reserve_recovery(method, login, ip) do
    reserve_for({:recovery_code, method}, login, ip, System.monotonic_time(:millisecond))
  end

  def reserve_passkey(operation, key, ip) do
    reserve_for({:passkey, operation}, key, ip, System.monotonic_time(:millisecond))
  end

  defp reserve_for(method, login, ip, now) do
    login_key = {method, :login, :crypto.hash(:sha256, login)}
    ip_key = {method, :ip, ip}
    pair = pair_key(login_key, ip)

    case Cachex.transaction(@cache, [pair, login_key, ip_key], fn cache ->
           reserve_attempt(cache, pair, [{login_key, @login_limit}, {ip_key, @ip_limit}], now)
         end) do
      {:ok, :ok} -> :ok
      {:ok, wait} -> {:error, {:rate_limited, div(wait + 999, 1000)}}
      {:error, _reason} -> {:error, {:rate_limited, 1}}
    end
  end

  @spec reset(binary(), :inet.ip_address() | nil) :: :ok
  def reset(login, ip) do
    pair = pair_key({:password, :login, :crypto.hash(:sha256, login)}, ip)
    Cachex.transaction(@cache, [pair], fn cache -> Cachex.del(cache, pair) end)
    :ok
  end

  defp reserve_attempt(cache, pair, limits, now) do
    {attempts, ready_at} = Cachex.get!(cache, pair) || {0, now}

    windows =
      Enum.map(limits, fn {key, limit} ->
        {count, ends_at} = current_window(cache, key, now)
        {key, count, ends_at, limit}
      end)

    wait =
      Enum.reduce(windows, max(0, ready_at - now), fn {_, count, ends_at, limit}, wait ->
        if count >= limit, do: max(wait, ends_at - now), else: wait
      end)

    if wait == 0 do
      attempts = min(attempts + 1, 7)
      Cachex.put!(cache, pair, {attempts, now + delay(attempts)}, expire: @pair_ttl)

      Enum.each(windows, fn {key, count, ends_at, _limit} ->
        Cachex.put!(cache, key, {count + 1, ends_at}, expire: ends_at - now)
      end)

      :ok
    else
      wait
    end
  end

  defp current_window(cache, key, now) do
    case Cachex.get!(cache, key) do
      {count, ends_at} when ends_at > now -> {count, ends_at}
      _ -> {0, now + @window}
    end
  end

  defp pair_key({method, :login, login_hash}, ip), do: {method, :pair, login_hash, ip}

  defp delay(attempts) when attempts < 3, do: 0
  defp delay(3), do: :timer.seconds(2)
  defp delay(4), do: :timer.seconds(5)
  defp delay(5), do: :timer.seconds(15)
  defp delay(6), do: :timer.seconds(30)
  defp delay(7), do: :timer.seconds(60)
end
