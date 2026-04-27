class CreatePlaylistMappings < ActiveRecord::Migration[8.1]
  def change
    create_table :playlist_mappings do |t|
      t.references :user, null: false, foreign_key: true
      t.references :canonical_playlist, null: false, foreign_key: true
      t.string :service, null: false
      t.string :external_id, null: false
      t.string :last_seen_snapshot_hash
      t.datetime :last_synced_at
      t.string :remote_name
      t.text :metadata

      t.timestamps
    end
    add_index :playlist_mappings, [ :canonical_playlist_id, :service ], unique: true
    add_index :playlist_mappings, [ :user_id, :service, :external_id ], unique: true
  end
end
