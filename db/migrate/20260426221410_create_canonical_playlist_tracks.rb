class CreateCanonicalPlaylistTracks < ActiveRecord::Migration[8.1]
  def change
    create_table :canonical_playlist_tracks do |t|
      t.references :canonical_playlist, null: false, foreign_key: true
      t.references :canonical_track, null: false, foreign_key: true
      t.datetime :first_seen_at
      t.string :source_service
      t.string :source_external_id
      t.integer :source_sync_run_id

      t.timestamps
    end
    add_index :canonical_playlist_tracks, [ :canonical_playlist_id, :canonical_track_id ], unique: true, name: "index_cpt_unique"
  end
end
