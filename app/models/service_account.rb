class ServiceAccount < ApplicationRecord
  SERVICES = %w[spotify ytm pandora].freeze
  STATUSES = %w[active reauth_required disabled].freeze

  belongs_to :user

  encrypts :credentials
  serialize :credentials, coder: JSON
  serialize :metadata, coder: JSON

  validates :service, inclusion: { in: SERVICES }
  validates :status, inclusion: { in: STATUSES }
  validates :user_id, uniqueness: { scope: :service }

  def reauth_required?
    status == "reauth_required"
  end
end
