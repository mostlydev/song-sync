class CreateMatchReviews < ActiveRecord::Migration[8.1]
  def change
    create_table :match_reviews do |t|
      t.references :user, null: false, foreign_key: true
      t.string :source_service, null: false
      t.string :source_external_id, null: false
      t.string :target_service, null: false
      t.text :candidate_payload
      t.string :status, null: false, default: "open"
      t.string :chosen_external_id
      t.integer :sync_run_id

      t.timestamps
    end
  end
end
