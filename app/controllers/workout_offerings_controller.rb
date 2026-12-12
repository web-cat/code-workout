class WorkoutOfferingsController < ApplicationController
  # Isn't this handled by authorize_resource already?
  # skip_before_action :authenticate_user!, :only => :practice

  before_action :resolve_section_offering, only: [:show, :practice, :review, :start_attempt, :reset_attempt]
  load_and_authorize_resource
  skip_authorize_resource :only => [:practice, :activity_log, :error, :start_attempt, :reset_attempt, :export_exercise_scores]
  skip_load_resource :only => [:error]

  #~ Action methods ...........................................................
  after_action :allow_iframe, only: :practice


  # --------------------------------------------------------------
  # /courses/:organization_id/:course_id/:term_id/:id
  def show
    if @workout_offering
      @workout = Workout.includes(
        :tags,
        :exercise_workouts,
        workout_offerings: [course_offering: [:term, :course]]
      ).find_by(id: @workout_offering.workout_id) || @workout_offering.workout
      @course_offering = @workout_offering.course_offering
      @course = @course_offering.andand.course
      @term = @course_offering.andand.term
      @organization = @course.andand.organization
      @user_course_role = @course_offering.andand.role_for_user(current_user)
      is_creator_or_owner = current_user && (
        (@workout.respond_to?(:creator_id) && @workout.creator_id.present? && @workout.creator_id == current_user.id) ||
        (@workout.respond_to?(:creator) && @workout.creator.present? && @workout.creator == current_user) ||
        (current_user.respond_to?(:id) && @workout.respond_to?(:owners) && (
          @workout.owners.respond_to?(:exists?) ? @workout.owners.exists?(current_user.id) : (@workout.owners.respond_to?(:include?) && @workout.owners.include?(current_user))
        ))
      )
      @is_staff = current_user.andand.global_role.andand.is_admin? || @user_course_role.andand.is_staff? || is_creator_or_owner
      @manages_course = current_user.andand.global_role.andand.is_admin? || @user_course_role.andand.can_manage_course? || is_creator_or_owner
      @can_view_as_student = @is_staff
      @as_student = @can_view_as_student && params[:student].to_b
      @past_scores = @workout_offering.scores_for(current_user)
      @active_score = @workout_offering.active_score_for(current_user)
      @can_retake = @workout_offering.can_start_new_attempt?(current_user)
      @effective_score = @workout_offering.effective_score_for(current_user)
      @workout_score = @active_score || @workout_offering.kept_workout_score_for(current_user) || @workout_offering.latest_score_for(current_user)
      is_active_or_review = @active_score.present? || (@workout_score.present? && (@workout_score.respond_to?(:closed?) && @workout_score.closed?))
      @exs = if (!@is_staff || @as_student) && is_active_or_review && @workout_score && @workout_score.respond_to?(:workout_score_exercises) && @workout_score.workout_score_exercises.any?
        @workout_score.workout_score_exercises.includes(
          exercise: [
            :tags,
            :taggings,
            :languages,
            current_version: :prompts
          ]
        ).map(&:exercise)
      elsif @workout
        @workout.exercises.includes(
          :tags,
          :taggings,
          :languages,
          current_version: :prompts
        )
      else
        []
      end


      if @workout_score
        @scoring_attempts_by_version_id = @workout_score.scored_attempts.group_by(&:exercise_version_id)
      else
        @scoring_attempts_by_version_id = {}
      end
      @attempts_by_version_id = {}

      if current_user
        ActivityLog.create(
          user: (current_user.is_a?(User) ? current_user : nil),
          workout: (@workout.is_a?(Workout) ? @workout : nil),
          workout_offering: (@workout_offering.is_a?(WorkoutOffering) ? @workout_offering : nil),
          workout_score: (@workout_score.is_a?(WorkoutScore) ? @workout_score : nil),
          activity: 'workout_view',
          ip_address: request.remote_ip,
          user_agent: request.user_agent,
          lms_instance_id: @workout_offering.andand.lms_instance_id,
          lti_launch: false
        )
      end
    end
    render 'workouts/show'
  end


  # --------------------------------------------------------------
  def review
    if @workout_offering
      @workout = Workout.includes(
        :tags,
        :exercise_workouts
      ).find_by(id: @workout_offering.workout_id) || @workout_offering.workout
      @course_offering = @workout_offering.course_offering
      @course = @course_offering.andand.course
      @term = @course_offering.andand.term
      @organization = @course.andand.organization
      review_user = params[:review_user_id] ? User.find_by(id: params[:review_user_id]) : current_user
      @all_scores = @workout_offering.scores_for(review_user)
      if params[:workout_score_id].present?
        @workout_score = @all_scores.find { |s| s.id.to_s == params[:workout_score_id].to_s }
      elsif params[:attempt_number].present?
        @workout_score = @all_scores.find { |s| s.attempt_number.to_s == params[:attempt_number].to_s }
      end
      @workout_score ||= @workout_offering.kept_workout_score_for(review_user) || @workout_offering.latest_score_for(review_user)

      @exs = if @workout_score && @workout_score.respond_to?(:workout_score_exercises) && @workout_score.workout_score_exercises.any?
        @workout_score.workout_score_exercises.includes(
          exercise: [
            :tags,
            :taggings,
            :languages,
            current_version: :prompts
          ]
        ).map(&:exercise)
      elsif @workout
        @workout.exercises.includes(
          :tags,
          :taggings,
          :languages,
          current_version: :prompts
        )
      else
        []
      end

      if @workout_score
        @scoring_attempts_by_version_id = @workout_score.scored_attempts.group_by(&:exercise_version_id)
      end
    end
    render 'workouts/review'
  end


  # --------------------------------------------------------------
  def reset_attempt
    @workout_offering ||= WorkoutOffering.find_by(id: params[:id])
    unless @workout_offering
      redirect_to root_path, alert: 'Workout offering not found.' and return
    end

    is_staff = current_user && (
      current_user.global_role.andand.is_admin? ||
      @workout_offering.course_offering.is_staff?(current_user) ||
      @workout_offering.workout.creator_id == current_user.id ||
      @workout_offering.workout.owners.exists?(current_user.id)
    )
    unless is_staff
      redirect_to root_path, alert: 'You are not authorized to reset this attempt.' and return
    end

    scores = WorkoutScore.where(workout_offering_id: @workout_offering.id, user_id: current_user.id)
    scores.destroy_all

    redirect_to organization_workout_offering_path(
      organization_id: @workout_offering.course_offering.course.organization.slug,
      course_id: @workout_offering.course_offering.course.slug,
      term_id: @workout_offering.course_offering.term.slug,
      id: @workout_offering.id
    ), notice: 'Your test attempt has been reset.'
  end


  # --------------------------------------------------------------
  def export_exercise_scores
    @workout_offering ||= WorkoutOffering.find_by(id: params[:id])
    unless @workout_offering
      redirect_to root_path, alert: 'Workout offering not found.' and return
    end

    workout = @workout_offering.workout
    course_offering = @workout_offering.course_offering
    is_staff = current_user && (
      current_user.global_role.andand.is_admin? ||
      course_offering.is_staff?(current_user) ||
      workout.creator_id == current_user.id ||
      workout.owners.exists?(current_user.id)
    )
    unless is_staff
      redirect_to root_path, alert: 'You are not authorized to export scores for this workout.' and return
    end

    all_sections = params[:all_sections].nil? ? true : params[:all_sections].to_b
    offerings = if all_sections
      WorkoutOffering.joins(:course_offering)
                     .where(
                       workout_id: workout.id,
                       course_offerings: {
                         course_id: course_offering.course_id,
                         term_id: course_offering.term_id
                       }
                     )
                     .includes(course_offering: [:course, :term])
                     .to_a
    else
      [@workout_offering]
    end

    csv_data = WorkoutOffering.export_exercise_scores_csv(offerings, workout)
    filename = "#{workout.name.parameterize}-exercise-scores.csv"
    send_data csv_data, filename: filename, type: 'text/csv; charset=utf-8'
  end


  # --------------------------------------------------------------
  def start_attempt
    @workout_offering ||= WorkoutOffering.find_by(id: params[:id])
    unless @workout_offering
      redirect_to root_path, alert: 'Workout offering not found.' and return
    end

    if !@workout_offering.ip_allowed?(request.remote_ip, current_user, nil)
      if current_user
        ActivityLog.create(
          user: (current_user.is_a?(User) ? current_user : nil),
          workout: (@workout_offering.workout.is_a?(Workout) ? @workout_offering.workout : nil),
          workout_offering: @workout_offering,
          workout_score: nil,
          activity: 'practice_view_ip_blocked',
          ip_address: request.remote_ip,
          user_agent: request.user_agent,
          lms_instance_id: @workout_offering.andand.lms_instance_id,
          lti_launch: false
        )
      end
      @message = "This workout cannot be accessed from your network location (#{request.remote_ip})."
      render 'workout_offerings/error' and return
    end

    if !@workout_offering.user_agent_allowed?(request.user_agent, current_user, nil)
      if current_user
        ActivityLog.create(
          user: (current_user.is_a?(User) ? current_user : nil),
          workout: (@workout_offering.workout.is_a?(Workout) ? @workout_offering.workout : nil),
          workout_offering: @workout_offering,
          workout_score: nil,
          activity: 'practice_view_user_agent_blocked',
          ip_address: request.remote_ip,
          user_agent: request.user_agent,
          lms_instance_id: @workout_offering.andand.lms_instance_id,
          lti_launch: false
        )
      end
      @message = "This workout requires a specific browser (such as LockDown Browser or Secure Exam Browser) and cannot be accessed from your current browser."
      render 'workout_offerings/error' and return
    end

    is_staff = @workout_offering.course_offering.is_staff?(current_user)
    now = Time.zone.now
    opens = @workout_offering.opening_date_for(current_user)
    deadline = @workout_offering.hard_deadline_for(current_user)

    if !is_staff && opens.present? && opens > now
      redirect_to organization_workout_offering_path(
        organization_id: @workout_offering.course_offering.course.organization.slug,
        course_id: @workout_offering.course_offering.course.slug,
        term_id: @workout_offering.course_offering.term.slug,
        id: @workout_offering.id
      ), notice: 'This workout is not yet open for practice.' and return
    end

    if !is_staff && deadline.present? && now > deadline
      redirect_to organization_workout_offering_path(
        organization_id: @workout_offering.course_offering.course.organization.slug,
        course_id: @workout_offering.course_offering.course.slug,
        term_id: @workout_offering.course_offering.term.slug,
        id: @workout_offering.id
      ), notice: 'The deadline has passed for this workout.' and return
    end

    if !is_staff && @workout_offering.attempts_taken_for(current_user) > 0 && @workout_offering.attempts_left_for(current_user) <= 0
      redirect_to organization_workout_offering_path(
        organization_id: @workout_offering.course_offering.course.organization.slug,
        course_id: @workout_offering.course_offering.course.slug,
        term_id: @workout_offering.course_offering.term.slug,
        id: @workout_offering.id
      ), notice: 'You have completed all allowed attempts for this workout.' and return
    end

    if @workout_offering.can_start_new_attempt?(current_user)
      new_score = @workout_offering.active_score_for(current_user)
      if new_score.nil?
        next_num = @workout_offering.attempts_taken_for(current_user) + 1
        clean_ua = request.user_agent.to_s.strip
        new_score_attrs = {
          user: current_user,
          workout_offering: @workout_offering,
          workout: @workout_offering.workout,
          attempt_number: next_num,
          score: 0,
          exercises_completed: 0,
          exercises_remaining: @workout_offering.workout.exercises.count,
          started_at: Time.zone.now,
          last_ip_address: request.remote_ip.to_s.strip,
          lis_outcome_service_url: params[:lis_outcome_service_url] || session[:lis_outcome_service_url],
          lis_result_sourcedid: params[:lis_result_sourcedid] || session[:lis_result_sourcedid]
        }
        if WorkoutScore.column_names.include?('last_user_agent_id')
          ua_record = UserAgent.find_or_create_by_raw(clean_ua)
          new_score_attrs[:last_user_agent_id] = ua_record&.id
        elsif WorkoutScore.column_names.include?('last_user_agent')
          new_score_attrs[:last_user_agent] = clean_ua
        end
        new_score = WorkoutScore.create!(new_score_attrs)
      end

      first_ex = @workout_offering.workout.first_exercise(new_score)
      redirect_to organization_workout_offering_exercise_path(
        organization_id: @workout_offering.course_offering.course.organization.slug,
        course_id: @workout_offering.course_offering.course.slug,
        term_id: @workout_offering.course_offering.term.slug,
        workout_offering_id: @workout_offering.id,
        workout_score_id: new_score.id,
        id: first_ex.id
      )
    else
      redirect_to organization_workout_offering_path(
        organization_id: @workout_offering.course_offering.course.organization.slug,
        course_id: @workout_offering.course_offering.course.slug,
        term_id: @workout_offering.course_offering.term.slug,
        id: @workout_offering.id
      ), alert: 'You cannot start a new attempt at this time.'
    end
  end


  # --------------------------------------------------------------
  # Controller action to add an extension for a workout offering
  # to a student.
  def add_extension
    if params[:user_id] && student = User.find(params[:user_id]) &&
        workoutoffering = WorkoutOffering.find(params[:workout_offering_id])
      if params[:soft_deadline] && params[:hard_deadline]
        normalized_hard_deadline = params[:hard_deadline]
        normalized_soft_deadline = params[:soft_deadline]
        extension = StudentExtension.new(user: student, workout_offering: workoutoffering,
          hard_deadline: normalized_hard_deadline, soft_deadline: normalized_soft_deadline)
        if extension.save
          redirect_to root_path, notice: 'Extension success'
        else
          redirect_to root_path, notice: 'Failed to create extension'
        end
      else
        redirect_to root_path, notice: 'Both deadlines need to be specified' and return
      end
    else
      redirect_to root_path, notice: 'User not found' and return
    end
  end


  # -------------------------------------------------------------
  def practice
    # must include the oauth proxy object
    require 'oauth/request_proxy/rack_request'
    @lti_launch = params[:lti_launch]
    if @lti_launch
      lti_enroll
    end
    if @workout_offering
      active_ws = @workout_offering.active_score_for(current_user)
      active_ws ||= @workout_offering.score_for(current_user) unless @workout_offering.score_for(current_user).andand.closed?
      score_for_check = (active_ws && !active_ws.closed?) ? active_ws : nil
      if !@workout_offering.ip_allowed?(request.remote_ip, current_user, score_for_check)
        if current_user
          lti_context = lti_context_for_token(@lti_launch)
          ActivityLog.create(
            user: (current_user.is_a?(User) ? current_user : nil),
            workout: (@workout_offering.workout.is_a?(Workout) ? @workout_offering.workout : nil),
            workout_offering: @workout_offering,
            workout_score: (score_for_check.is_a?(WorkoutScore) ? score_for_check : nil),
            activity: 'practice_view_ip_blocked',
            ip_address: request.remote_ip,
            user_agent: request.user_agent,
            lms_instance_id: lti_context.andand[:lms_instance_id] || session[:lms_instance_id] || @workout_offering.andand.lms_instance_id,
            lti_launch: @lti_launch.present?
          )
        end
        @message = "This workout cannot be accessed from your network location (#{request.remote_ip})."
        if @lti_launch
          render 'lti/error' and return
        else
          render 'workout_offerings/error' and return
        end
      end

      if !@workout_offering.user_agent_allowed?(request.user_agent, current_user, score_for_check)
        if current_user
          lti_context = lti_context_for_token(@lti_launch)
          ActivityLog.create(
            user: (current_user.is_a?(User) ? current_user : nil),
            workout: (@workout_offering.workout.is_a?(Workout) ? @workout_offering.workout : nil),
            workout_offering: @workout_offering,
            workout_score: (score_for_check.is_a?(WorkoutScore) ? score_for_check : nil),
            activity: 'practice_view_user_agent_blocked',
            ip_address: request.remote_ip,
            user_agent: request.user_agent,
            lms_instance_id: lti_context.andand[:lms_instance_id] || session[:lms_instance_id] || @workout_offering.andand.lms_instance_id,
            lti_launch: @lti_launch.present?
          )
        end
        @message = "This workout requires a specific browser (such as LockDown Browser or Secure Exam Browser) and cannot be accessed from your current browser."
        if @lti_launch
          render 'lti/error' and return
        else
          render 'workout_offerings/error' and return
        end
      end

      is_staff = @workout_offering.course_offering.is_staff?(current_user)
      now = Time.zone.now
      opens = @workout_offering.opening_date_for(current_user)
      deadline = @workout_offering.hard_deadline_for(current_user)

      if score_for_check.nil? && !is_staff
        if opens.present? && opens > now
          redirect_to organization_workout_offering_path(
            organization_id: @workout_offering.course_offering.course.organization.slug,
            course_id: @workout_offering.course_offering.course.slug,
            term_id: @workout_offering.course_offering.term.slug,
            id: @workout_offering.id
          ), notice: 'This workout is not yet open for practice.' and return
        end

        if deadline.present? && now > deadline
          redirect_to organization_workout_offering_path(
            organization_id: @workout_offering.course_offering.course.organization.slug,
            course_id: @workout_offering.course_offering.course.slug,
            term_id: @workout_offering.course_offering.term.slug,
            id: @workout_offering.id
          ), notice: 'The deadline has passed for this workout.' and return
        end

        if @workout_offering.attempts_taken_for(current_user) > 0 && @workout_offering.attempts_left_for(current_user) <= 0
          redirect_to organization_workout_offering_path(
            organization_id: @workout_offering.course_offering.course.organization.slug,
            course_id: @workout_offering.course_offering.course.slug,
            term_id: @workout_offering.course_offering.term.slug,
            id: @workout_offering.id
          ), notice: 'You have completed all allowed attempts for this workout.' and return
        end
      end

      unless current_user.andand.can? :practice, @workout_offering
        @message = 'You are not authorized to access that workout offering.'
        if !@workout_offering.published &&
            @workout_offering.course_offering.is_student?(current_user)
          @message = "#{@message} Your instructor has not yet published it."
        end

        if @lti_launch
          render 'lti/error' and return
        else
          flash[:error] = @message
          redirect_to root_path and return
        end
      end

      lis_outcome_service_url = params[:lis_outcome_service_url]
      lis_result_sourcedid = params[:lis_result_sourcedid]
      ex1 = nil
      if params[:exercise_id]
        ex1 = Exercise.find_by(id: params[:exercise_id])
        # FIXME: need to check that ex1 is actually in this workout
      end
      session[:workout_feedback] = Hash.new
      session[:workout_feedback]['workout'] =
        "You have attempted Workout #{@workout_offering.workout.name}"

      @workout_score = @workout_offering.score_for(current_user)

      should_force_lti = !@lti_launch &&
        (@workout_offering.lms_assignment_id.present? ||
         @workout_offering.lti_assignment_id.present?) &&
        (@workout_score.nil? ||
        @workout_score.lis_result_sourcedid.nil? ||
        @workout_score.lis_outcome_service_url.nil?)

      if should_force_lti && !current_user.manages?(@workout_offering.course_offering)
        @message = "This assignment must be accessed through your course's " +
          "Learning Management System (like Canvas)."
        @redirect_url = @workout_offering.lms_assignment_url
        render 'lti/error' and return
      end

      if current_user
        @workout_score = params[:workout_score_id].present? ? WorkoutScore.find_by(id: params[:workout_score_id]) : nil
        @workout_score ||= active_ws

        if @workout_score.nil?
          if @workout_offering.attempts_taken_for(current_user) == 0 && @workout_offering.can_be_practiced_by?(current_user)
            @workout_score = WorkoutScore.new(
              score: 0,
              exercises_completed: 0,
              exercises_remaining: @workout_offering.workout.exercises.length,
              user: current_user,
              workout_offering: @workout_offering,
              workout: @workout_offering.workout,
              attempt_number: 1,
              started_at: Time.zone.now,
              last_ip_address: request.remote_ip.to_s.strip
            )
            clean_ua = request.user_agent.to_s.strip
            if @workout_score.respond_to?(:last_user_agent_id)
              ua_record = UserAgent.find_or_create_by_raw(clean_ua)
              @workout_score.last_user_agent_id = ua_record&.id
            elsif @workout_score.respond_to?(:last_user_agent)
              @workout_score.last_user_agent = clean_ua
            end
            @workout_score.lis_outcome_service_url = lis_outcome_service_url
            @workout_score.lis_result_sourcedid = lis_result_sourcedid
            @workout_score.save!
          elsif @workout_offering.can_start_new_attempt?(current_user)
            if params[:new_attempt] == '1'
              next_num = @workout_offering.attempts_taken_for(current_user) + 1
              @workout_score = WorkoutScore.new(
                score: 0,
                exercises_completed: 0,
                exercises_remaining: @workout_offering.workout.exercises.length,
                user: current_user,
                workout_offering: @workout_offering,
                workout: @workout_offering.workout,
                attempt_number: next_num,
                started_at: Time.zone.now,
                last_ip_address: request.remote_ip.to_s.strip
              )
              clean_ua = request.user_agent.to_s.strip
              if @workout_score.respond_to?(:last_user_agent_id)
                ua_record = UserAgent.find_or_create_by_raw(clean_ua)
                @workout_score.last_user_agent_id = ua_record&.id
              elsif @workout_score.respond_to?(:last_user_agent)
                @workout_score.last_user_agent = clean_ua
              end
              @workout_score.lis_outcome_service_url = lis_outcome_service_url
              @workout_score.lis_result_sourcedid = lis_result_sourcedid
              @workout_score.save!
            else
              redirect_to organization_workout_offering_path(
                organization_id: @workout_offering.course_offering.course.organization.slug,
                course_id: @workout_offering.course_offering.course.slug,
                term_id: @workout_offering.course_offering.term.slug,
                id: @workout_offering.id) and return
            end
          else
            redirect_to organization_workout_offering_path(
              organization_id: @workout_offering.course_offering.course.organization.slug,
              course_id: @workout_offering.course_offering.course.slug,
              term_id: @workout_offering.course_offering.term.slug,
              id: @workout_offering.id),
              notice: "You have completed all allowed attempts or the deadline has passed for this workout." and return
          end
        end

        if @workout_score.andand.closed?
          policy = @workout_offering.workout_policy
          can_review = (policy.nil? || policy.see_answers != false) &&
            (!policy.andand.no_review_before_close || @workout_offering.shutdown?)
          if ex1.present? && can_review
            redirect_to organization_workout_offering_exercise_path(
              id: ex1.id,
              organization_id: @workout_offering.course_offering.course.organization.slug,
              course_id: @workout_offering.course_offering.course.slug,
              term_id: @workout_offering.course_offering.term.slug,
              workout_offering_id: @workout_offering.id,
              workout_score_id: @workout_score.id,
              lti_launch: @lti_launch
            ) and return
          elsif @workout_offering.can_start_new_attempt?(current_user)
            redirect_to organization_workout_offering_path(
              organization_id: @workout_offering.course_offering.course.organization.slug,
              course_id: @workout_offering.course_offering.course.slug,
              term_id: @workout_offering.course_offering.term.slug,
              id: @workout_offering.id),
              notice: "Your previous attempt has closed. You may start a new attempt." and return
          else
            redirect_to organization_workout_offering_path(
              organization_id: @workout_offering.course_offering.course.organization.slug,
              course_id: @workout_offering.course_offering.course.slug,
              term_id: @workout_offering.course_offering.term.slug,
              id: @workout_offering.id),
              notice: "The time limit has passed for this workout." and return
          end
        end

        if @lti_launch.present?
          lti_context = lti_context_for_token(@lti_launch)
          ActivityLog.create(
            user: (current_user.is_a?(User) ? current_user : nil),
            workout: (@workout_offering.workout.is_a?(Workout) ? @workout_offering.workout : nil),
            workout_offering: (@workout_offering.is_a?(WorkoutOffering) ? @workout_offering : nil),
            workout_score: (@workout_score.is_a?(WorkoutScore) ? @workout_score : nil),
            activity: 'lti_launch',
            ip_address: request.remote_ip,
            user_agent: request.user_agent,
            lms_instance_id: lti_context.andand[:lms_instance_id] || session[:lms_instance_id] || @workout_offering.andand.lms_instance_id,
            lti_launch: true
          )
        end
      end
      if ex1.nil?
        ex1 = @workout_offering.workout.first_exercise(@workout_score)
      end
      if @workout_offering.course_offering.is_staff?(current_user) &&
          !@workout_offering.published &&
          (@workout_offering.opening_date.nil? ||
           @workout_offering.opening_date < DateTime.now)
        flash[:warning] = 'This workout offering is OPEN but currently ' +
          'UNPUBLISHED. It cannot be accessed by students.'
      end
      redirect_to organization_workout_offering_exercise_path(
        id: ex1.id,
        organization_id:
          @workout_offering.course_offering.course.organization.slug,
        course_id: @workout_offering.course_offering.course.slug,
        term_id: @workout_offering.course_offering.term.slug,
        workout_offering_id: @workout_offering.id,
        workout_score_id: @workout_score.andand.id,
        lis_result_sourcedid: lis_result_sourcedid,
        lis_outcome_service_url: lis_outcome_service_url,
        lti_launch: @lti_launch,
        launch_presentation_document_target: params[:launch_presentation_document_target]
      )
    else
      redirect_to root_path, notice: 'Workout offering not found' and return
    end
  end


  # --------------------------------------------------------------
  def activity_log
    @workout_offering = WorkoutOffering.find(params[:id])
    @course_offering = @workout_offering.course_offering

    # Access control
    unless current_user.global_role.is_admin? || @course_offering.is_staff?(current_user)
      redirect_to root_path, notice: 'You are not authorized to view this page.' and return
    end

    @workout_score = WorkoutScore.find(params[:workout_score_id])
    @student = @workout_score.user
    @exercise_id = params[:exercise_id]
    @exercise = Exercise.find_by(id: @exercise_id) if @exercise_id.present?

    # Fetch events
    @activity_logs = ActivityLog.where(workout_score: @workout_score).
      or(ActivityLog.where(workout_offering: @workout_offering, user: @student))
    @attempts = Attempt.where(workout_score: @workout_score)
    @visualization_loggings = VisualizationLogging.where(workout_score: @workout_score)

    if @exercise_id.present?
      @activity_logs = @activity_logs.where(exercise_id: @exercise_id)
      @attempts = @attempts.joins(:exercise_version).where(exercise_versions: { exercise_id: @exercise_id })
      @visualization_loggings = @visualization_loggings.where(exercise_id: @exercise_id)
    end

    # Combine and sort events
    @events = []

    @activity_logs.each do |log|
      @events << {
        type: 'activity',
        time: log.created_at,
        activity: log.activity,
        ip: log.ip_address,
        user_agent: log.respond_to?(:user_agent) ? log.user_agent : nil,
        lti: log.lti_launch,
        details: log
      }
    end

    @attempts.each do |attempt|
      @events << {
        type: 'attempt',
        time: attempt.submit_time,
        activity: 'evaluated',
        score: attempt.score,
        ip: attempt.ip_address,
        user_agent: attempt.respond_to?(:user_agent) ? attempt.user_agent : nil,
        lti: attempt.lti_launch,
        details: attempt
      }
    end

    @visualization_loggings.each do |log|
      @events << {
        type: 'visualization',
        time: log.created_at,
        activity: 'visualized',
        ip: log.ip_address,
        lti: log.lti_launch,
        details: log
      }
    end

    @events.sort_by! { |e| e[:time] }.reverse!
  end


  # --------------------------------------------------------------
  def error
    @workout_offering = WorkoutOffering.find_by(id: params[:id])
    @message = params[:message] || flash[:error] || "This workout cannot be accessed from your network location (#{request.remote_ip})."
    render 'workout_offerings/error'
  end


  # --------------------------------------------------------------
  private

    def lti_enroll
      @workout_offering = WorkoutOffering.find_by(id: params[:id])
      @course_offering = @workout_offering.course_offering

      if @course_offering &&
        @course_offering.can_enroll? &&
        !@course_offering.is_enrolled?(current_user)

        CourseEnrollment.create(
        course_offering: @course_offering,
        user: current_user,
        course_role: CourseRole.student)
      end
    end

    def resolve_section_offering
      return unless params[:id].present?

      @workout_offering = WorkoutOffering.includes(
        :student_extensions,
        workout: [
          :tags,
          :owners,
          :exercise_workouts,
          { exercises: :current_version }
        ],
        course_offering: [:term, { course: :organization }]
      ).find_by(id: params[:id])
      return unless @workout_offering

      course_offering = @workout_offering.course_offering
      return unless course_offering && current_user

      # If current_user is already enrolled or staff in this section, proceed normally
      return if course_offering.is_staff?(current_user) || course_offering.is_enrolled?(current_user)

      # Check if current_user is enrolled in a sibling section for the same course and term
      enrolled_offerings = current_user.course_offerings_for_term(course_offering.term, course_offering.course)
      if enrolled_offerings.any?
        sister_offering = WorkoutOffering.where(
          course_offering_id: enrolled_offerings.map(&:id),
          workout_id: @workout_offering.workout_id
        ).first

        if sister_offering
          target_path = case action_name
          when 'practice'
            organization_workout_offering_practice_path(
              organization_id: sister_offering.course_offering.course.organization.slug,
              course_id: sister_offering.course_offering.course.slug,
              term_id: sister_offering.course_offering.term.slug,
              id: sister_offering.id,
              exercise_id: params[:exercise_id],
              lti_launch: params[:lti_launch]
            )
          when 'review'
            organization_workout_offering_review_path(
              organization_id: sister_offering.course_offering.course.organization.slug,
              course_id: sister_offering.course_offering.course.slug,
              term_id: sister_offering.course_offering.term.slug,
              id: sister_offering.id,
              review_user_id: params[:review_user_id] || current_user.id
            )
          else
            organization_workout_offering_path(
              organization_id: sister_offering.course_offering.course.organization.slug,
              course_id: sister_offering.course_offering.course.slug,
              term_id: sister_offering.course_offering.term.slug,
              id: sister_offering.id
            )
          end
          redirect_to target_path and return
        end
      end
    end

    def was_nonce_used_in_last_x_minutes?(nonce, minutes=60)
      # some kind of caching solution or something to keep a short-term memory of used nonces
      false
    end

end
