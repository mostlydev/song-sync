class CreateMatchCaches < ActiveRecord::Migration[8.1]
  def change
    create_table :match_caches do |t|
      t.string :service_a, null: false
      t.string :external_id_a, null: false
      t.string :service_b, null: false
      t.string :external_id_b, null: false
      t.string :decision, null: false
      t.float :confidence
      t.string :method, null: false
      t.datetime :resolved_at
      t.string :model
      t.text :features

      t.timestamps
    end
    add_index :match_caches, [ :service_a, :external_id_a ]
    add_index :match_caches, [ :service_b, :external_id_b ]
  end
end
