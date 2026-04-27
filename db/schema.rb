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

ActiveRecord::Schema[8.1].define(version: 2026_04_27_212500) do
  create_table "canonical_playlist_tracks", force: :cascade do |t|
    t.integer "canonical_playlist_id", null: false
    t.integer "canonical_track_id", null: false
    t.datetime "created_at", null: false
    t.datetime "first_seen_at"
    t.string "source_external_id"
    t.string "source_service"
    t.integer "source_sync_run_id"
    t.datetime "updated_at", null: false
    t.index ["canonical_playlist_id", "canonical_track_id"], name: "index_cpt_unique", unique: true
    t.index ["canonical_playlist_id"], name: "index_canonical_playlist_tracks_on_canonical_playlist_id"
    t.index ["canonical_track_id"], name: "index_canonical_playlist_tracks_on_canonical_track_id"
  end

  create_table "canonical_playlists", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "is_liked", default: false, null: false
    t.text "metadata"
    t.string "name", null: false
    t.boolean "sync_enabled", default: true, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_canonical_playlists_on_user_id"
    t.index ["user_id"], name: "index_canonical_playlists_unique_liked_per_user", unique: true, where: "is_liked"
  end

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

  create_table "match_caches", force: :cascade do |t|
    t.float "confidence"
    t.datetime "created_at", null: false
    t.string "decision", null: false
    t.string "external_id_a", null: false
    t.string "external_id_b", null: false
    t.text "features"
    t.string "method", null: false
    t.string "model"
    t.datetime "resolved_at"
    t.string "service_a", null: false
    t.string "service_b", null: false
    t.datetime "updated_at", null: false
    t.index ["service_a", "external_id_a"], name: "index_match_caches_on_service_a_and_external_id_a"
    t.index ["service_b", "external_id_b"], name: "index_match_caches_on_service_b_and_external_id_b"
  end

  create_table "match_reviews", force: :cascade do |t|
    t.text "candidate_payload"
    t.string "chosen_external_id"
    t.datetime "created_at", null: false
    t.text "decision_features"
    t.string "source_external_id", null: false
    t.string "source_service", null: false
    t.string "status", default: "open", null: false
    t.integer "sync_run_id"
    t.string "target_service", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_match_reviews_on_user_id"
  end

  create_table "playlist_mappings", force: :cascade do |t|
    t.integer "canonical_playlist_id", null: false
    t.datetime "created_at", null: false
    t.string "external_id", null: false
    t.string "last_seen_snapshot_hash"
    t.datetime "last_synced_at"
    t.text "metadata"
    t.string "remote_name"
    t.string "service", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["canonical_playlist_id", "service"], name: "index_playlist_mappings_on_canonical_playlist_id_and_service", unique: true
    t.index ["canonical_playlist_id"], name: "index_playlist_mappings_on_canonical_playlist_id"
    t.index ["user_id", "service", "external_id"], name: "index_playlist_mappings_on_user_id_and_service_and_external_id", unique: true
    t.index ["user_id"], name: "index_playlist_mappings_on_user_id"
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

  create_table "sync_actions", force: :cascade do |t|
    t.string "action_type"
    t.integer "canonical_playlist_id"
    t.integer "canonical_track_id"
    t.datetime "created_at", null: false
    t.text "error_message"
    t.string "external_id"
    t.string "service"
    t.string "status"
    t.integer "sync_run_id", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["canonical_playlist_id"], name: "index_sync_actions_on_canonical_playlist_id"
    t.index ["canonical_track_id"], name: "index_sync_actions_on_canonical_track_id"
    t.index ["sync_run_id"], name: "index_sync_actions_on_sync_run_id"
    t.index ["user_id"], name: "index_sync_actions_on_user_id"
  end

  create_table "sync_locks", force: :cascade do |t|
    t.datetime "acquired_at", null: false
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "holder_id", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["expires_at"], name: "index_sync_locks_on_expires_at"
    t.index ["user_id"], name: "index_sync_locks_on_user_id", unique: true
  end

  create_table "sync_run_services", force: :cascade do |t|
    t.integer "added_tracks_count"
    t.datetime "created_at", null: false
    t.integer "created_playlists_count"
    t.text "error_message"
    t.integer "fetched_playlists_count"
    t.integer "fetched_tracks_count"
    t.integer "llm_calls_count", default: 0, null: false
    t.string "service"
    t.string "status"
    t.integer "sync_run_id", null: false
    t.datetime "updated_at", null: false
    t.index ["sync_run_id"], name: "index_sync_run_services_on_sync_run_id"
  end

  create_table "sync_runs", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "error_message"
    t.datetime "finished_at"
    t.datetime "started_at"
    t.string "status"
    t.text "summary"
    t.string "trigger"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_sync_runs_on_user_id"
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

  add_foreign_key "canonical_playlist_tracks", "canonical_playlists"
  add_foreign_key "canonical_playlist_tracks", "canonical_tracks"
  add_foreign_key "canonical_playlists", "users"
  add_foreign_key "match_reviews", "users"
  add_foreign_key "playlist_mappings", "canonical_playlists"
  add_foreign_key "playlist_mappings", "users"
  add_foreign_key "service_accounts", "users"
  add_foreign_key "sync_actions", "canonical_playlists"
  add_foreign_key "sync_actions", "canonical_tracks"
  add_foreign_key "sync_actions", "sync_runs"
  add_foreign_key "sync_actions", "users"
  add_foreign_key "sync_locks", "users"
  add_foreign_key "sync_run_services", "sync_runs"
  add_foreign_key "sync_runs", "users"
  add_foreign_key "track_mappings", "canonical_tracks"
end
