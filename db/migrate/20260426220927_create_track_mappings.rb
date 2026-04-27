class CreateTrackMappings < ActiveRecord::Migration[8.1]
  def change
    create_table :track_mappings do |t|
      t.references :canonical_track, null: false, foreign_key: true
      t.string :service, null: false
      t.string :external_id, null: false
      t.text :raw_metadata

      t.timestamps
    end
    add_index :track_mappings, [ :service, :external_id ], unique: true
  end
end
