class CreateSyncRunServices < ActiveRecord::Migration[8.1]
  def change
    create_table :sync_run_services do |t|
      t.references :sync_run, null: false, foreign_key: true
      t.string :service
      t.string :status
      t.integer :fetched_playlists_count
      t.integer :fetched_tracks_count
      t.integer :added_tracks_count
      t.integer :created_playlists_count
      t.text :error_message

      t.timestamps
    end
  end
end
