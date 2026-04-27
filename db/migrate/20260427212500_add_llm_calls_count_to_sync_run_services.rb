class AddLlmCallsCountToSyncRunServices < ActiveRecord::Migration[8.1]
  def change
    add_column :sync_run_services, :llm_calls_count, :integer, default: 0, null: false
  end
end
