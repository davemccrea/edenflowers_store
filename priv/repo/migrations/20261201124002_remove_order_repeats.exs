defmodule Edenflowers.Repo.Migrations.RemoveOrderRepeats do
  @moduledoc """
  Removes Repeating orders, retired before any was created in production
  (TASK-202.4). The column goes first, as its foreign key points at the table.
  """

  use Ecto.Migration

  def up do
    alter table(:orders) do
      remove :order_repeat_id
    end

    drop table(:order_repeats)
  end

  def down do
    create table(:order_repeats, primary_key: false) do
      add :id, :uuid, null: false, default: fragment("gen_random_uuid()"), primary_key: true
      add :every_weeks, :bigint, null: false
      add :next_on, :date

      add :inserted_at, :utc_datetime_usec,
        null: false,
        default: fragment("(now() AT TIME ZONE 'utc')")

      add :updated_at, :utc_datetime_usec,
        null: false,
        default: fragment("(now() AT TIME ZONE 'utc')")
    end

    alter table(:orders) do
      add :order_repeat_id,
          references(:order_repeats,
            column: :id,
            name: "orders_order_repeat_id_fkey",
            type: :uuid,
            prefix: "public"
          )
    end
  end
end
