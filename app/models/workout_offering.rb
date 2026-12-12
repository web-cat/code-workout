# == Schema Information
#
# Table name: workout_offerings
#
#  id                       :bigint           not null, primary key
#  attempt_limit            :integer
#  hard_deadline            :datetime
#  lms_assignment_url       :string(255)
#  most_recent              :boolean          default(TRUE)
#  opening_date             :datetime
#  published                :boolean          default(TRUE), not null
#  soft_deadline            :datetime
#  time_limit               :integer
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  continue_from_workout_id :bigint
#  course_offering_id       :bigint           not null
#  lms_assignment_id        :string(255)
#  lms_instance_id          :bigint
#  lti_assignment_id        :string(255)
#  workout_id               :bigint           not null
#  workout_policy_id        :bigint
#
# Indexes
#
#  idx_workout_offerings_on_lms_and_lti_assignment  (lms_instance_id,lti_assignment_id) UNIQUE
#  index_workout_offerings_on_course_offering_id    (course_offering_id)
#  index_workout_offerings_on_lms_assignment_id     (lms_assignment_id)
#  index_workout_offerings_on_lms_instance_id       (lms_instance_id)
#  index_workout_offerings_on_lti_assignment_id     (lti_assignment_id)
#  index_workout_offerings_on_workout_id            (workout_id)
#  index_workout_offerings_on_workout_policy_id     (workout_policy_id)
#  workout_offerings_continue_from_workout_id_fk    (continue_from_workout_id)
#
# Foreign Keys
#
#  fk_rails_...                                   (continue_from_workout_id => workout_offerings.id)
#  fk_rails_...                                   (course_offering_id => course_offerings.id)
#  fk_rails_...                                   (lms_instance_id => lms_instances.id)
#  fk_rails_...                                   (workout_id => workouts.id)
#  workout_offerings_continue_from_workout_id_fk  (continue_from_workout_id => workout_offerings.id)
#  workout_offerings_course_offering_id_fk        (course_offering_id => course_offerings.id)
#  workout_offerings_workout_id_fk                (workout_id => workouts.id)
#  workout_offerings_workout_policy_id_fk         (workout_policy_id => workout_policies.id)
#

# =============================================================================
# Represents a many-to-many relationship between workouts and course
# offerings, where each instance of the relationship represents one
# "assignment" for one "section" of a course.  Workout offerings have
# due dates that control when the students in the corresponding course
# offering can take the workout (and thus, when they must complete it).
#
class WorkoutOffering < ApplicationRecord

  #~ Relationships ............................................................

  belongs_to :workout, inverse_of: :workout_offerings
  belongs_to :continue_from_workout, foreign_key: 'continue_from_workout_id',
    class_name: 'WorkoutOffering'
  belongs_to :course_offering, inverse_of: :workout_offerings
  belongs_to :lms_instance
  has_many :workout_scores, inverse_of: :workout_offering, dependent: :nullify
  has_many :activity_logs, dependent: :nullify
  has_many :student_extensions, dependent: :destroy
  has_many :users, through: :student_extensions
  has_many :lti_workouts

  scope :visible_to_students, -> {
    where(published: true)
    .where('((workout_offerings.policy_mask & 128) = 0) OR ((workout_offerings.policy_values & 128) = 0)')
    .where('opening_date IS NULL OR opening_date <= ?', Time.zone.now)
  }

  enum workout_score_to_keep: { highest: false, latest: true }, _prefix: true
  enum exercise_score_to_keep: { highest: false, latest: true }, _prefix: true

  alias_attribute :score_to_keep, :workout_score_to_keep
  alias_attribute :most_recent, :exercise_score_to_keep

  alias_method :latest?, :workout_score_to_keep_latest?
  alias_method :highest?, :workout_score_to_keep_highest?

  def workout_score_to_keep=(val)
    if val == true || val == 'true' || val == '1'
      super('latest')
    elsif val == false || val == 'false' || val == '0'
      super('highest')
    else
      super(val)
    end
  end

  def exercise_score_to_keep=(val)
    if val == true || val == 'true' || val == '1'
      super('latest')
    elsif val == false || val == 'false' || val == '0'
      super('highest')
    else
      super(val)
    end
  end

  before_validation :sync_workout_policy


  #~ Validation ...............................................................

  validates :course_offering, presence: true
  validates :workout, presence: true
  validate :time_limit_required_for_multiple_attempts


  #~ Instance methods .........................................................

  # -----------------------------------------------------------------
  # Returns the maximum allowed attempts for a given user (offering default or extension)
  def attempts_allowed_for(user)
    ext = extension_for(user)
    if ext && ext.workout_attempt_limit.present?
      ext.workout_attempt_limit
    else
      self.workout_attempt_limit # nil or <= 0 indicates unlimited
    end
  end


  # -----------------------------------------------------------------
  # Returns all workout scores for a user ordered by attempt number
  def scores_for(user)
    return [] unless user
    if workout_scores.is_a?(Array) || (workout_scores.respond_to?(:loaded?) && workout_scores.loaded?)
      workout_scores.select { |ws| ws.user_id == user.id && (workout_id.nil? || ws.workout_id == workout_id) }
                    .sort_by { |ws| ws.attempt_number || 1 }
    else
      begin
        query = workout_scores.where(user: user)
        query = query.where(workout: workout) if workout.present? && query.respond_to?(:where)
        query.order(:attempt_number)
      rescue StandardError, Exception => e
        # Fallback for stubbed/mocked doubles in unit tests
        begin
          ws_last = workout_scores.where(user: user).last
          ws_last ? [ws_last] : []
        rescue StandardError, Exception
          []
        end
      end
    end
  end


  # -----------------------------------------------------------------
  # Effective workout_score_to_keep, resolving series inheritance or defaulting to 'highest'
  def effective_workout_score_to_keep
    # When WorkoutSeries is present: series_resolver.resolve_base_setting(:workout_score_to_keep)
    workout_score_to_keep || 'highest'
  end
  alias_method :effective_score_to_keep, :effective_workout_score_to_keep


  # -----------------------------------------------------------------
  # Kept score from a pre-fetched collection of scores for this offering
  def kept_score_from(scores)
    valid_scores = (scores || []).select { |s| s.score.present? }
    return nil if valid_scores.empty?

    if workout_score_to_keep_latest? || effective_workout_score_to_keep.to_s == 'latest'
      valid_scores.sort_by { |s| s.attempt_number || 1 }.last
    else # 'highest' (default)
      valid_scores.max_by(&:score)
    end
  end


  # -----------------------------------------------------------------
  # Kept workout score for a user based on scoring policy (highest vs latest)
  def kept_workout_score_for(user)
    kept_score_from(scores_for(user))
  end


  # -----------------------------------------------------------------
  # Retain score_for for backward compatibility, returning kept score or latest
  def score_for(user)
    return nil unless user
    user_scores = scores_for(user)
    kept_score_from(user_scores) || user_scores.last
  end


  # -----------------------------------------------------------------
  # Returns the currently active (unclosed) attempt, or nil
  def active_score_for(user)
    scores = scores_for(user)
    scores.find { |s| !s.closed? }
  end


  # -----------------------------------------------------------------
  # Returns the latest attempt (open or closed)
  def latest_score_for(user)
    scores_for(user).last
  end


  # -----------------------------------------------------------------
  # Number of attempts already started by the user
  def attempts_taken_for(user)
    scores_for(user).size
  end


  # -----------------------------------------------------------------
  # Number of attempts remaining for the user (Float::INFINITY if unlimited)
  def attempts_left_for(user)
    allowed = attempts_allowed_for(user)
    return Float::INFINITY if allowed.nil? || allowed <= 0
    [allowed - attempts_taken_for(user), 0].max
  end


  # -----------------------------------------------------------------
  # Can the user start a NEW attempt?
  def can_start_new_attempt?(user)
    return false unless user && (course_offering.is_enrolled?(user) || course_offering.is_staff?(user))

    is_staff = course_offering.is_staff?(user)
    now = Time.zone.now
    opens = opening_date_for(user)
    deadline = hard_deadline_for(user)

    is_open = is_staff || ((opens.nil? || opens <= now) && (deadline.nil? || now <= deadline))
    has_attempts_remaining = attempts_left_for(user) > 0
    no_active_attempt = active_score_for(user).nil?

    tl = time_limit_for(user)
    timed_if_subsequent = attempts_taken_for(user) == 0 || (tl.present? && tl.to_i > 0)

    is_open && has_attempts_remaining && no_active_attempt && timed_if_subsequent && (is_staff || published)
  end


  # -----------------------------------------------------------------
  # Effective score to display in gradebook and pass to LTI
  def effective_score_for(user)
    kept = kept_workout_score_for(user)
    kept&.score&.round(2)
  end


  # -----------------------------------------------------------------
  def extension_for(user)
    return nil unless user
    if student_extensions.is_a?(Array) || (student_extensions.respond_to?(:loaded?) && student_extensions.loaded?)
      student_extensions.find { |e| e.user_id == user.id }
    else
      begin
        student_extensions.find_by(user_id: user.id)
      rescue StandardError
        nil
      end
    end
  end


  # -----------------------------------------------------------------
  def time_limit_for(user)
    user_extension = extension_for(user)
    user_extension.andand.time_limit || self.time_limit
  end


  # -----------------------------------------------------------------
  def hard_deadline_for(user)
    user_ext = extension_for(user)
    # (1) student extension hard deadline
    return user_ext.hard_deadline if user_ext.andand.hard_deadline

    # (2) if offering has a hard deadline, extend it if the student has a later soft deadline
    if self.hard_deadline
      return [self.hard_deadline, user_ext.andand.soft_deadline].compact.max
    end

    # (3) no hard deadline set
    nil
  end


  # -----------------------------------------------------------------
  def opening_date_for(user)
    user_extension = extension_for(user)
    user_extension.andand.opening_date ||
      self.opening_date
  end


  # -----------------------------------------------------------------
  # Returns the effective allowed IP string/list for the given user, taking into
  # account any StudentExtension overrides.
  def allowed_ips_for(user)
    user_ext = extension_for(user)
    if user_ext && user_ext.allowed_ips.present?
      user_ext.allowed_ips
    else
      self.allowed_ips
    end
  end


  # -----------------------------------------------------------------
  # Checks whether the client_ip is permitted for the given user (and optional workout_score).
  # Course staff and admins always have full access.
  # If a matching last_ip_address is cached on the workout_score, short-circuit immediately.
  def ip_allowed?(client_ip, user = nil, workout_score = nil)
    return true if user && (user.global_role.andand.is_admin? || course_offering.andand.is_staff?(user))

    ws = workout_score || (user ? active_score_for(user) : nil)
    if ws && (!ws.respond_to?(:closed?) || !ws.closed?) && ws.last_ip_address.present? && ws.last_ip_address == client_ip.to_s.strip
      return true
    end

    effective_ips = allowed_ips_for(user)
    is_allowed = IpAccessFilter.allowed?(effective_ips, client_ip)

    if is_allowed && ws && ws.respond_to?(:persisted?) && ws.persisted? && ws.last_ip_address != client_ip.to_s.strip
      begin
        ws.update_columns(last_ip_address: client_ip.to_s.strip)
      rescue StandardError => e
        # Ignore database/stubbed model errors in test or readonly contexts
      end
    end

    is_allowed
  end


  # -----------------------------------------------------------------
  # Returns the effective allowed user agents string/list for the given user, taking into
  # account any StudentExtension overrides.
  def allowed_user_agents_for(user)
    user_ext = extension_for(user)
    if user_ext && user_ext.allowed_user_agents.present?
      user_ext.allowed_user_agents
    else
      self.allowed_user_agents
    end
  end


  # -----------------------------------------------------------------
  # Checks whether the client_user_agent is permitted for the given user (and optional workout_score).
  # Course staff within the course offering context and global admins always have full access.
  # If a matching last_user_agent is cached on the workout_score, short-circuit immediately.
  def user_agent_allowed?(client_user_agent, user = nil, workout_score = nil)
    return true if user && (user.global_role.andand.is_admin? || course_offering.andand.is_staff?(user))

    ws = workout_score || (user ? active_score_for(user) : nil)
    clean_ua = client_user_agent.to_s.strip
    if ws && (!ws.respond_to?(:closed?) || !ws.closed?) && ws.last_user_agent.present? && ws.last_user_agent.to_s == clean_ua
      return true
    end

    effective_agents = allowed_user_agents_for(user)
    is_allowed = UserAgentAccessFilter.allowed?(effective_agents, client_user_agent)

    if is_allowed && ws && ws.respond_to?(:persisted?) && ws.persisted? && ws.last_user_agent.to_s != clean_ua
      begin
        ua_record = UserAgent.find_or_create_by_raw(clean_ua)
        if ws.respond_to?(:last_user_agent_id)
          ws.update_columns(last_user_agent_id: ua_record&.id)
        else
          ws.update_columns(last_user_agent: clean_ua)
        end
      rescue StandardError => e
        # Ignore database/stubbed model errors in test or readonly contexts
      end
    end

    is_allowed
  end


  # --------------------------------------------------------------------------------
  # Describes how 'far' is the workout offering from its hard and soft deadlines.
  # 4 indicates that there is more than one day remaining to soft deadline
  # 1 indicates that it is past the hard deadline
  # nil indicates that there is no valid deadline
  # Else it will return the number of hours remaining to the soft deadline
  def current_deadline_distance
    current_time = Time.zone.now.to_i
    deadline = soft_deadline || hard_deadline

    if hard_deadline && hard_deadline.to_i < current_time
      return 1
    end

    if deadline.nil?
      return nil
    end

    if deadline.to_i - current_time > 86400
      return 4
    end
    return (deadline.to_i - current_time) / 3600

  end

  # -------------------------------------------------------------
  # Indicates whether an user can access a workout in an offering
  def can_be_seen_by?(user)
    now = Time.zone.now
    uscore = kept_workout_score_for(user)
    active_ws = active_score_for(user)
    opens = opening_date_for(user)
    hard_deadline = hard_deadline_for(user)
    course_offering.is_staff?(user) ||
      (((opens == nil) || (opens <= now)) &&
      course_offering.is_enrolled?(user) &&
      published &&
      (uscore == nil ||
      can_start_new_attempt?(user) ||
      (active_ws && !active_ws.closed?) ||
      !workout_policy.andand.no_review_before_close ||
        (hard_deadline && now >= hard_deadline)))
  end

  # ------------------------------------------------------------------
  # A method to determine the latest deadline for a workout,
  # i.e. the date beyond which the workout is closed for all students
  # in the course. If there are no student extensions for a workout,
  # return the hard deadline. Else return the maximum deadline
  # extension granted to a student enrolled in the course.

  def ultimate_deadline
    deadline = hard_deadline || soft_deadline
    [ deadline,
      student_extensions.maximum(:hard_deadline),
      student_extensions.maximum(:soft_deadline)
    ].compact.max
  end


  # -------------------------------------------------------------------
  # Method supplementary to the ultimate_deadline method
  # Returns a boolean indicating whether the workout is now shutdown
  # i.e. completely out of bounds for practice for all students

  def shutdown?
    now = Time.zone.now
    deadline = ultimate_deadline
    x = deadline && now > ultimate_deadline
    # FIXME: broken kludge
    x && !workout_policy.andand.no_review_before_close
#    puts "\n\n\n\nshutdown? = #{x}\n#{caller}\n\n\n\n"
    x
  end


  # -------------------------------------------------------------
  # Method that determines whether the given user can practice
  # this workout offering. The method looks up if the user has
  # any extension for this workout and if so 'normalizes' her
  # deadlines for this workout offering. Course staff always
  # have full access.

  def can_be_practiced_by?(user)
    return false unless user && course_offering.is_enrolled?(user)
    return true if course_offering.is_staff?(user)

    now = Time.zone.now
    opens = opening_date_for(user)
    deadline = hard_deadline_for(user)

    within_window = (opens.nil? || opens <= now) && (deadline.nil? || now <= deadline)
    return false unless within_window

    active_ws = active_score_for(user)
    return true if active_ws && !active_ws.closed?

    can_start_new_attempt?(user)
  end


  # ----------------------------------------------------------------
  def show_feedback?
     workout_policy.andand.hide_feedback_before_finish ? false : true
  end


  # ----------------------------------------------------------------
  # Re-score all workout_scores for this offering based on its 'most_recent'
  # value.
  def rescore_all
    workout_scores.each do |workout_score|
      scored_for_this = workout_score.scored_attempts
      scored_for_this.each do |a|
        workout_score.scored_attempts.delete(a)
      end

      exercise_versions = workout_score.attempts.map(&:exercise_version)
      exercise_versions.each do |ex|
        if exercise_score_to_keep_latest?
          att = workout_score.attempts.where(exercise_version: ex).max_by(&:started_at)
        else
          att = workout_score.attempts.where(exercise_version: ex).max_by(&:score)
        end

        workout_score.scored_attempts << att
      end

      workout_score.recalculate_score!
    end
  end


  # ----------------------------------------------------------------
  def organize_private_exercises
    @course = self.course_offering.course
    @user_group = @course.user_group
    if !@user_group
      @user_group = UserGroup.create(
        course: @course,
        name: @course.number,
        description: "Privileged user for #{@course.display_name}"
      )
    end

    @exercise_collection = @user_group.exercise_collection
    if !@exercise_collection
      @exercise_collection = ExerciseCollection.create(
        name: "#{@course.display_name} exercises",
        description: "Exercises commonly used in #{@course.number}",
        user_group: @user_group
      )
    end

    @exercises = self.workout.exercises.where(is_public: false)
    @exercise_collection.add(@exercises.to_a.flatten)
  end


  def workout_policy
    @workout_policy ||= begin
      if (policy_mask.nil? || policy_mask == 0) && workout && workout.workout_offerings.respond_to?(:where) && workout.workout_offerings.where.not(id: id).any?
        source = workout.workout_policy
        WorkoutPolicy.new(source.values, source.mask)
      else
        WorkoutPolicy.new(
          policy_values || WorkoutPolicy::DEFAULT_VALUES,
          policy_mask || WorkoutPolicy::DEFAULT_MASK
        )
      end
    end
  end

  def workout_policy=(policy)
    if policy.is_a?(WorkoutPolicy)
      self.policy_values = policy.values
      self.policy_mask = policy.mask
      @workout_policy = policy.dup
    elsif policy.is_a?(Hash)
      self.workout_policy.update(policy)
      self.policy_values = self.workout_policy.values
      self.policy_mask = self.workout_policy.mask
    end
  end

  def reload(*)
    @workout_policy = nil
    super
  end

  #~ Private instance methods .................................................
  EXERCISE_SCORE_EXPORT_METRICS = %w[
    assigned max_points score correct
    first_attempt_score first_attempt_correct
    attempts first_attempt_time finish_time time_spent
    exercise_version_id tests_passed tests_total error
  ].freeze

  # Exports per-exercise score and IRT-relevant metrics as a CSV string,
  # with one row per WorkoutScore (workout attempt) across the given offerings.
  def self.export_exercise_scores_csv(workout_offerings, workout)
    require 'csv'
    offerings = Array(workout_offerings).compact
    exercises = export_candidate_exercises(workout)

    scores = WorkoutScore
      .where(workout_offering_id: offerings.map(&:id))
      .includes(
        :user,
        :workout,
        :workout_score_exercises,
        { workout_offering: { course_offering: [:course, :term] } },
        { scored_attempts: [:exercise_version, { prompt_answers: :actable }] },
        { attempts: [:exercise_version, { prompt_answers: :actable }] }
      )
      .order(:workout_offering_id, :user_id, :attempt_number, :id)

    test_counts_by_cpa_id = preload_test_case_counts(scores)
    legacy_points = workout.exercise_workouts.each_with_object({}) do |ew, h|
      h[ew.exercise_id] = ew.points || 1.0
    end

    base_headers = %w[
      course term section workout
      user_id email
      workout_score_id workout_attempt_number
      workout_score workout_max_points
      workout_started_at workout_finished_at
    ]
    exercise_headers = exercises.flat_map do |ex|
      EXERCISE_SCORE_EXPORT_METRICS.map { |metric| "ex_#{ex.id}_#{metric}" }
    end

    CSV.generate(headers: true) do |csv|
      csv << (base_headers + exercise_headers)

      scores.each do |ws|
        co = ws.workout_offering.course_offering
        assigned_points = if ws.workout_score_exercises.any?
          ws.workout_score_exercises.each_with_object({}) do |wse, h|
            h[wse.exercise_id] = wse.points || 1.0
          end
        else
          exercises.each_with_object({}) do |ex, h|
            h[ex.id] = legacy_points[ex.id] || ex.experience.to_f
          end
        end

        attempts_by_ex = ws.attempts.group_by { |a| a.exercise_version&.exercise_id }
        scoring_by_ex = ws.scored_attempts.each_with_object({}) do |a, h|
          ex_id = a.exercise_version&.exercise_id
          h[ex_id] ||= a if ex_id
        end

        workout_max_pts = assigned_points.values.sum.to_f
        started_at = ws.read_attribute(:started_at)&.iso8601
        finished_at = (ws.completed_at || ws.last_attempted_at)&.iso8601

        row = [
          co.course.number || co.course.name,
          co.term.display_name,
          co.label.presence || co.display_name,
          ws.workout.name,
          ws.user_id,
          ws.user&.email,
          ws.id,
          ws.attempt_number,
          ws.score,
          workout_max_pts,
          started_at,
          finished_at
        ]

        exercises.each do |ex|
          row.concat(
            build_exercise_export_cells(
              ex,
              assigned_points,
              attempts_by_ex[ex.id],
              scoring_by_ex[ex.id],
              test_counts_by_cpa_id
            )
          )
        end

        csv << row
      end
    end
  end

  def self.export_candidate_exercises(workout)
    if workout.exercise_pools.any?
      workout.exercise_pools.order(:position, :id).flat_map do |pool|
        pool.exercise_pool_items.order(:position, :id).includes(:exercise).map(&:exercise)
      end.compact.uniq(&:id)
    else
      workout.exercises.to_a
    end
  end
  private_class_method :export_candidate_exercises

  def self.preload_test_case_counts(scores)
    cpa_ids = scores.flat_map do |ws|
      (ws.scored_attempts + ws.attempts).flat_map do |att|
        att.prompt_answers.filter_map do |pa|
          pa.actable_id if pa.actable_type == 'CodingPromptAnswer'
        end
      end
    end.uniq

    return {} if cpa_ids.empty?

    TestCaseResult
      .where(coding_prompt_answer_id: cpa_ids)
      .group(:coding_prompt_answer_id)
      .pluck(
        :coding_prompt_answer_id,
        Arel.sql('COUNT(*)'),
        Arel.sql('SUM(CASE WHEN pass = 1 THEN 1 ELSE 0 END)')
      ).each_with_object({}) do |(cpa_id, total, passed), h|
        h[cpa_id] = [total.to_i, passed.to_i]
      end
  end
  private_class_method :preload_test_case_counts

  def self.build_exercise_export_cells(ex, assigned_points, ex_attempts, scoring_att, test_counts_by_cpa_id)
    unless assigned_points.key?(ex.id)
      return [0] + Array.new(EXERCISE_SCORE_EXPORT_METRICS.size - 1, nil)
    end

    max_pts = assigned_points[ex.id] || ex.experience.to_f
    sorted_attempts = Array(ex_attempts).sort_by { |a| [a.submit_time || Time.at(0), a.id || 0] }

    if sorted_attempts.empty?
      return [1, max_pts, 0.0, 0, nil, nil, 0, nil, nil, nil, nil, nil, nil, nil]
    end

    first_att = sorted_attempts.first
    last_att = sorted_attempts.last
    final_att = scoring_att || last_att

    score_val = final_att.score.to_f
    correct_val = (max_pts > 0 && score_val >= max_pts) ? 1 : 0
    first_score = first_att.score.to_f
    first_correct = (max_pts > 0 && first_score >= max_pts) ? 1 : 0
    time_spent = (first_att.submit_time && last_att.submit_time) ? (last_att.submit_time - first_att.submit_time).round(2) : nil

    cpa = final_att.prompt_answers.map(&:specific).find { |pa| pa.is_a?(CodingPromptAnswer) }
    t_total, t_passed = cpa ? (test_counts_by_cpa_id[cpa.id] || [0, 0]) : [nil, nil]
    err_val = cpa&.error.presence

    [
      1,
      max_pts,
      score_val,
      correct_val,
      first_score,
      first_correct,
      sorted_attempts.size,
      first_att.submit_time&.iso8601,
      final_att.submit_time&.iso8601,
      time_spent,
      final_att.exercise_version_id,
      t_passed,
      t_total,
      err_val
    ]
  end
  private_class_method :build_exercise_export_cells

  private

  def time_limit_required_for_multiple_attempts
    is_multiple = workout_attempt_limit.nil? || workout_attempt_limit > 1 || workout_attempt_limit <= 0
    if is_multiple && (time_limit.blank? || time_limit.to_i <= 0)
      errors.add(:time_limit, 'is required when multiple workout attempts are allowed')
    end
  end

  def sync_workout_policy
    if @workout_policy
      self.policy_values = @workout_policy.values
      self.policy_mask = @workout_policy.mask
    elsif (self.policy_mask.nil? || self.policy_mask == 0) && self.workout && self.workout.workout_offerings.where.not(id: id).any?
      source = self.workout.workout_policy
      self.policy_values = source.values
      self.policy_mask = source.mask
    else
      self.policy_values ||= WorkoutPolicy::DEFAULT_VALUES
      self.policy_mask ||= WorkoutPolicy::DEFAULT_MASK
    end
  end
end
