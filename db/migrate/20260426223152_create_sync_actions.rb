class CreateSyncActions < ActiveRecord::Migration[8.1]
  def change
    create_table :sync_actions do |t|
      t.references :sync_run, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.string :action_type
      t.string :service
      t.references :canonical_playlist, foreign_key: true
      t.references :canonical_track, foreign_key: true
      t.string :external_id
      t.string :status
      t.text :error_message

      t.timestamps
    end
  end
end
