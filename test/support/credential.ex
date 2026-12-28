defmodule Sentry.Credential do
  @moduledoc false

  @derive {Inspect, except: [:value]}
  defstruct [:name, :value]
end
