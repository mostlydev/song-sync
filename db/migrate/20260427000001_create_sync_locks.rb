class CreateSyncLocks < ActiveRecord::Migration[8.1]
  def change
    create_table :sync_locks do |t|
      t.references :user, null: false, foreign_key: true, index: { unique: true }
      t.string :holder_id, null: false
      t.datetime :acquired_at, null: false
      t.datetime :expires_at, null: false

      t.timestamps
    end

    add_index :sync_locks, :expires_at
  end
end
