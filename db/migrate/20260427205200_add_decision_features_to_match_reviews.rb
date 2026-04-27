class AddDecisionFeaturesToMatchReviews < ActiveRecord::Migration[8.1]
  def change
    add_column :match_reviews, :decision_features, :text
  end
end
