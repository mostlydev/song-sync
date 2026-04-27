module ReviewQueue
  class List < ApplicationService
    def initialize(user:)
      @user = user
    end

    def call
      MatchReview.where(user: @user, status: "open").order(created_at: :desc).to_a
    end
  end
end
