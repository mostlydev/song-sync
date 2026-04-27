class CreateServiceAccounts < ActiveRecord::Migration[8.1]
  def change
    create_table :service_accounts do |t|
      t.references :user, null: false, foreign_key: true
      t.string :service, null: false
      t.text :credentials
      t.string :external_user_id
      t.string :status, null: false, default: "active"
      t.datetime :last_synced_at
      t.datetime :reauth_required_at
      t.text :metadata

      t.timestamps
    end
    add_index :service_accounts, [ :user_id, :service ], unique: true
  end
end
