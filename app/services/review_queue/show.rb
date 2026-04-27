module ReviewQueue
  class Show < ApplicationService
    def initialize(id:, include_closed: false)
      @id = id
      @include_closed = include_closed
    end

    def call
      review = MatchReview.find_by(id: @id)
      return nil if review.nil?
      return nil if review.status != "open" && !@include_closed

      review
    end
  end
end
