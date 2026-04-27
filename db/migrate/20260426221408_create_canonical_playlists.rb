class CreateCanonicalPlaylists < ActiveRecord::Migration[8.1]
  def change
    create_table :canonical_playlists do |t|
      t.references :user, null: false, foreign_key: true
      t.string :name, null: false
      t.text :description
      t.boolean :is_liked, null: false, default: false
      t.boolean :sync_enabled, null: false, default: true
      t.text :metadata

      t.timestamps
    end
    add_index :canonical_playlists, [ :user_id ], unique: true, where: "is_liked", name: "index_canonical_playlists_unique_liked_per_user"
  end
end
