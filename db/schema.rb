# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_04_26_220927) do
  create_table "canonical_tracks", force: :cascade do |t|
    t.string "album"
    t.string "artist", null: false
    t.datetime "created_at", null: false
    t.integer "duration_ms"
    t.string "isrc"
    t.text "metadata"
    t.string "normalized_key"
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.index ["isrc"], name: "index_canonical_tracks_on_isrc"
    t.index ["normalized_key"], name: "index_canonical_tracks_on_normalized_key"
  end

  create_table "service_accounts", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "credentials"
    t.string "external_user_id"
    t.datetime "last_synced_at"
    t.text "metadata"
    t.datetime "reauth_required_at"
    t.string "service", null: false
    t.string "status", default: "active", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["user_id", "service"], name: "index_service_accounts_on_user_id_and_service", unique: true
    t.index ["user_id"], name: "index_service_accounts_on_user_id"
  end

  create_table "track_mappings", force: :cascade do |t|
    t.integer "canonical_track_id", null: false
    t.datetime "created_at", null: false
    t.string "external_id", null: false
    t.text "raw_metadata"
    t.string "service", null: false
    t.datetime "updated_at", null: false
    t.index ["canonical_track_id"], name: "index_track_mappings_on_canonical_track_id"
    t.index ["service", "external_id"], name: "index_track_mappings_on_service_and_external_id", unique: true
  end

  create_table "users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.boolean "local_only", default: false, null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
  end

  add_foreign_key "service_accounts", "users"
  add_foreign_key "track_mappings", "canonical_tracks"
end
