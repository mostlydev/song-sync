class CreateCanonicalTracks < ActiveRecord::Migration[8.1]
  def change
    create_table :canonical_tracks do |t|
      t.string :title, null: false
      t.string :artist, null: false
      t.string :album
      t.integer :duration_ms
      t.string :isrc
      t.string :normalized_key
      t.text :metadata

      t.timestamps
    end
    add_index :canonical_tracks, :isrc
    add_index :canonical_tracks, :normalized_key
  end
end
