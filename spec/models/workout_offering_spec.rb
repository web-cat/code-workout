require 'spec_helper'

describe WorkoutOffering, type: :model do
  describe "#can_be_practiced_by?" do
    let(:user) { FactoryBot.build_stubbed(:user, id: 1) }
    let(:course_offering) { FactoryBot.build_stubbed(:course_offering, id: 10) }
    let(:workout_offering) do
      FactoryBot.build_stubbed(
        :workout_offering,
        id: 20,
        course_offering: course_offering,
        opening_date: 2.days.ago,
        soft_deadline: 2.days.from_now,
        hard_deadline: 3.days.from_now
      )
    end

    before do
      allow(course_offering).to receive(:is_enrolled?).with(user).and_return(true)
      allow(course_offering).to receive(:is_staff?).with(user).and_return(false)
      allow(workout_offering).to receive(:workout_scores).and_return(double(where: double(last: nil, order: []), loaded?: false))
    end

    it "returns true when within open dates and hard deadline" do
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.can_be_practiced_by?(user)).to be true
    end

    it "honors opening_date and hard_deadline from student_extensions" do
      extension = FactoryBot.build_stubbed(
        :student_extension,
        user: user,
        workout_offering: workout_offering,
        opening_date: 5.days.ago,
        hard_deadline: 7.days.from_now
      )
      allow(workout_offering).to receive(:student_extensions).and_return([extension])
      expect(workout_offering.can_be_practiced_by?(user)).to be true
    end

    it "returns true after soft deadline when hard_deadline is unset" do
      workout_offering.soft_deadline = 1.day.ago
      workout_offering.hard_deadline = nil
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.can_be_practiced_by?(user)).to be true
    end
  end

  describe "#hard_deadline_for" do
    let(:user) { FactoryBot.build_stubbed(:user, id: 1) }
    let(:workout_offering) do
      FactoryBot.build_stubbed(
        :workout_offering,
        id: 20,
        soft_deadline: 1.day.ago,
        hard_deadline: nil
      )
    end

    it "returns nil when hard_deadline is unset, even if soft_deadline is set" do
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.hard_deadline_for(user)).to be_nil
    end

    it "returns offering hard_deadline when set" do
      workout_offering.hard_deadline = 2.days.from_now
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.hard_deadline_for(user)).to eq(workout_offering.hard_deadline)
    end

    it "overrides with student extension hard_deadline if present" do
      ext = FactoryBot.build_stubbed(
        :student_extension,
        user: user,
        workout_offering: workout_offering,
        hard_deadline: 5.days.from_now
      )
      allow(workout_offering).to receive(:student_extensions).and_return([ext])
      expect(workout_offering.hard_deadline_for(user)).to eq(ext.hard_deadline)
    end

    it "extends offering hard_deadline if student extension soft_deadline is later" do
      workout_offering.hard_deadline = 2.days.from_now
      ext = FactoryBot.build_stubbed(
        :student_extension,
        user: user,
        workout_offering: workout_offering,
        soft_deadline: 4.days.from_now,
        hard_deadline: nil
      )
      allow(workout_offering).to receive(:student_extensions).and_return([ext])
      expect(workout_offering.hard_deadline_for(user)).to eq(ext.soft_deadline)
    end
  end

  describe "#ip_allowed?" do
    let(:user) { FactoryBot.build_stubbed(:user, id: 1) }
    let(:course_offering) { FactoryBot.build_stubbed(:course_offering, id: 10) }
    let(:workout_offering) do
      FactoryBot.build_stubbed(
        :workout_offering,
        id: 20,
        course_offering: course_offering,
        allowed_ips: '192.168.1.0/24'
      )
    end

    before do
      allow(course_offering).to receive(:is_staff?).with(user).and_return(false)
      allow(user).to receive(:global_role).and_return(double(is_admin?: false))
      allow(workout_offering).to receive(:score_for).with(user).and_return(nil)
    end

    it "allows any IP when offering has no IP restrictions" do
      workout_offering.allowed_ips = nil
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.ip_allowed?('203.0.113.5', user)).to be true
    end

    it "allows matching IP and disallows non-matching IP" do
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.ip_allowed?('192.168.1.50', user)).to be true
      expect(workout_offering.ip_allowed?('10.0.0.1', user)).to be false
    end

    it "bypasses restrictions for course staff" do
      allow(course_offering).to receive(:is_staff?).with(user).and_return(true)
      expect(workout_offering.ip_allowed?('10.0.0.1', user)).to be true
    end

    it "bypasses restrictions for admins" do
      allow(user).to receive(:global_role).and_return(double(is_admin?: true))
      expect(workout_offering.ip_allowed?('10.0.0.1', user)).to be true
    end

    it "allows student extension to override with different IP subnet" do
      ext = FactoryBot.build_stubbed(
        :student_extension,
        user: user,
        workout_offering: workout_offering,
        allowed_ips: '10.0.0.0/8'
      )
      allow(workout_offering).to receive(:student_extensions).and_return([ext])
      expect(workout_offering.ip_allowed?('10.5.5.5', user)).to be true
      expect(workout_offering.ip_allowed?('192.168.1.50', user)).to be false
    end

    it "allows student extension with 'any' to completely remove restrictions" do
      ext = FactoryBot.build_stubbed(
        :student_extension,
        user: user,
        workout_offering: workout_offering,
        allowed_ips: 'any'
      )
      allow(workout_offering).to receive(:student_extensions).and_return([ext])
      expect(workout_offering.ip_allowed?('203.0.113.195', user)).to be true
    end

    it "short-circuits via workout_score last_ip_address without running IP filter" do
      workout_score = double('WorkoutScore', last_ip_address: '10.0.0.1')
      # Even though 10.0.0.1 is not in 192.168.1.0/24, if already cached as valid, it short-circuits
      expect(IpAccessFilter).not_to receive(:allowed?)
      expect(workout_offering.ip_allowed?('10.0.0.1', user, workout_score)).to be true
    end

    it "updates workout_score last_ip_address on successful evaluation of new IP" do
      workout_score = double('WorkoutScore', id: 99, last_ip_address: nil, persisted?: true)
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_score).to receive(:update_columns).with(last_ip_address: '192.168.1.50')
      expect(workout_offering.ip_allowed?('192.168.1.50', user, workout_score)).to be true
    end

    it "does NOT update workout_score last_ip_address on rejected evaluation" do
      workout_score = double('WorkoutScore', id: 99, last_ip_address: '192.168.1.10', persisted?: true)
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_score).not_to receive(:update_columns)
      expect(workout_offering.ip_allowed?('10.0.0.1', user, workout_score)).to be false
    end
  end

  describe "#user_agent_allowed?" do
    let(:course_offering) { FactoryBot.build_stubbed(:course_offering) }
    let(:workout_offering) do
      FactoryBot.build_stubbed(
        :workout_offering,
        course_offering: course_offering,
        allowed_user_agents: 'LockDown Browser, SEB'
      )
    end
    let(:user) { FactoryBot.build_stubbed(:user) }
    let(:lockdown_ua) { "Mozilla/5.0 (Windows NT 10.0; Win64; x64) LockDown Browser/2.0" }
    let(:seb_ua) { "Mozilla/5.0 (Macintosh) SEB/3.2.0" }
    let(:chrome_ua) { "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0.0.0" }

    before do
      allow(course_offering).to receive(:is_staff?).with(user).and_return(false)
      allow(user).to receive_message_chain(:global_role, :is_admin?).and_return(false)
    end

    it "returns true when workout offering has no user agent restrictions" do
      unrestricted_offering = FactoryBot.build_stubbed(:workout_offering, course_offering: course_offering, allowed_user_agents: nil)
      expect(unrestricted_offering.user_agent_allowed?(chrome_ua, user)).to be true
    end

    it "permits allowed user agent strings" do
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.user_agent_allowed?(lockdown_ua, user)).to be true
      expect(workout_offering.user_agent_allowed?(seb_ua, user)).to be true
    end

    it "rejects disallowed user agent strings" do
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_offering.user_agent_allowed?(chrome_ua, user)).to be false
    end

    it "always allows course offering staff to bypass restrictions" do
      allow(course_offering).to receive(:is_staff?).with(user).and_return(true)
      expect(workout_offering.user_agent_allowed?(chrome_ua, user)).to be true
    end

    it "always allows global admins to bypass restrictions" do
      admin = FactoryBot.build_stubbed(:user)
      allow(admin).to receive_message_chain(:global_role, :is_admin?).and_return(true)
      allow(course_offering).to receive(:is_staff?).with(admin).and_return(false)
      expect(workout_offering.user_agent_allowed?(chrome_ua, admin)).to be true
    end

    it "does NOT allow global non-admin roles (e.g. instructors not in this offering) to bypass" do
      instructor_user = FactoryBot.build_stubbed(:user)
      allow(instructor_user).to receive_message_chain(:global_role, :is_admin?).and_return(false)
      allow(course_offering).to receive(:is_staff?).with(instructor_user).and_return(false)
      expect(workout_offering.user_agent_allowed?(chrome_ua, instructor_user)).to be false
    end

    it "allows student extension to override with different browser requirement" do
      ext = FactoryBot.build_stubbed(
        :student_extension,
        user: user,
        workout_offering: workout_offering,
        allowed_user_agents: 'Firefox'
      )
      allow(workout_offering).to receive(:student_extensions).and_return([ext])
      expect(workout_offering.user_agent_allowed?('Mozilla/5.0 Firefox/121.0', user)).to be true
      expect(workout_offering.user_agent_allowed?(lockdown_ua, user)).to be false
    end

    it "allows student extension with 'any' to completely remove browser restrictions" do
      ext = FactoryBot.build_stubbed(
        :student_extension,
        user: user,
        workout_offering: workout_offering,
        allowed_user_agents: 'any'
      )
      allow(workout_offering).to receive(:student_extensions).and_return([ext])
      expect(workout_offering.user_agent_allowed?(chrome_ua, user)).to be true
    end

    it "short-circuits via workout_score last_user_agent without running filter" do
      workout_score = double('WorkoutScore', last_user_agent: chrome_ua)
      expect(UserAgentAccessFilter).not_to receive(:allowed?)
      expect(workout_offering.user_agent_allowed?(chrome_ua, user, workout_score)).to be true
    end

    it "updates workout_score last_user_agent on successful evaluation of new user agent" do
      workout_score = double('WorkoutScore', id: 99, last_user_agent: nil, persisted?: true)
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_score).to receive(:update_columns).with(last_user_agent: lockdown_ua)
      expect(workout_offering.user_agent_allowed?(lockdown_ua, user, workout_score)).to be true
    end

    it "does NOT update workout_score last_user_agent on rejected evaluation" do
      workout_score = double('WorkoutScore', id: 99, last_user_agent: lockdown_ua, persisted?: true)
      allow(workout_offering).to receive(:student_extensions).and_return([])
      expect(workout_score).not_to receive(:update_columns)
      expect(workout_offering.user_agent_allowed?(chrome_ua, user, workout_score)).to be false
    end
  end

  describe "associations" do
    it "nullifies activity_logs on destroy" do
      assoc = WorkoutOffering.reflect_on_association(:activity_logs)
      expect(assoc).not_to be_nil
      expect(assoc.macro).to eq(:has_many)
      expect(assoc.options[:dependent]).to eq(:nullify)
    end

    it "destroys student_extensions on destroy" do
      assoc = WorkoutOffering.reflect_on_association(:student_extensions)
      expect(assoc).not_to be_nil
      expect(assoc.macro).to eq(:has_many)
      expect(assoc.options[:dependent]).to eq(:destroy)
    end
  end

  describe "multiple attempts support" do
    let(:user) { FactoryBot.build_stubbed(:user, id: 1) }
    let(:workout) { FactoryBot.build_stubbed(:workout, id: 5) }
    let(:course_offering) { FactoryBot.build_stubbed(:course_offering, id: 10) }
    let(:workout_offering) do
      FactoryBot.build_stubbed(
        :workout_offering,
        id: 20,
        workout: workout,
        course_offering: course_offering,
        workout_attempt_limit: 2,
        time_limit: 30,
        workout_score_to_keep: :highest,
        exercise_score_to_keep: :latest,
        published: true,
        opening_date: 1.day.ago,
        hard_deadline: 2.days.from_now
      )
    end

    before do
      allow(course_offering).to receive(:is_enrolled?).with(user).and_return(true)
      allow(course_offering).to receive(:is_staff?).with(user).and_return(false)
      allow(workout_offering).to receive(:student_extensions).and_return([])
    end

    describe "#attempts_allowed_for" do
      it "returns the offering's workout_attempt_limit by default" do
        expect(workout_offering.attempts_allowed_for(user)).to eq(2)
      end

      it "overrides with student_extension workout_attempt_limit when present" do
        ext = FactoryBot.build_stubbed(:student_extension, user: user, workout_offering: workout_offering, workout_attempt_limit: 5)
        allow(workout_offering).to receive(:student_extensions).and_return([ext])
        expect(workout_offering.attempts_allowed_for(user)).to eq(5)
      end
    end

    describe "#effective_score_for and #kept_workout_score_for" do
      let(:ws1) { double('WorkoutScore', id: 101, user_id: 1, workout_id: 5, attempt_number: 1, score: 75.0, closed?: true) }
      let(:ws2) { double('WorkoutScore', id: 102, user_id: 1, workout_id: 5, attempt_number: 2, score: 95.0, closed?: true) }

      before do
        allow(workout_offering).to receive(:workout_scores).and_return([ws1, ws2])
      end

      it "keeps the highest score when workout_score_to_keep is highest" do
        workout_offering.workout_score_to_keep = :highest
        expect(workout_offering.effective_score_for(user)).to eq(95.0)
        expect(workout_offering.kept_workout_score_for(user)).to eq(ws2)
      end

      it "keeps the latest attempt score when workout_score_to_keep is latest" do
        workout_offering.workout_score_to_keep = :latest
        ws1_high = double('WorkoutScore', id: 101, user_id: 1, workout_id: 5, attempt_number: 1, score: 98.0, closed?: true)
        ws2_low = double('WorkoutScore', id: 102, user_id: 1, workout_id: 5, attempt_number: 2, score: 82.0, closed?: true)
        allow(workout_offering).to receive(:workout_scores).and_return([ws1_high, ws2_low])

        expect(workout_offering.effective_score_for(user)).to eq(82.0)
        expect(workout_offering.kept_workout_score_for(user)).to eq(ws2_low)
      end

      it "falls back to highest when workout_score_to_keep is nil" do
        workout_offering.workout_score_to_keep = nil
        expect(workout_offering.effective_workout_score_to_keep).to eq('highest')
        expect(workout_offering.effective_score_for(user)).to eq(95.0)
        expect(workout_offering.kept_workout_score_for(user)).to eq(ws2)
      end

      it "aliases latest? and highest? to workout_score_to_keep predicate methods" do
        workout_offering.workout_score_to_keep = :latest
        expect(workout_offering.latest?).to be true
        expect(workout_offering.highest?).to be false

        workout_offering.workout_score_to_keep = :highest
        expect(workout_offering.latest?).to be false
        expect(workout_offering.highest?).to be true
      end

      it "resolves kept score from a pre-fetched collection with kept_score_from" do
        workout_offering.workout_score_to_keep = :highest
        expect(workout_offering.kept_score_from([ws1, ws2])).to eq(ws2)

        workout_offering.workout_score_to_keep = :latest
        expect(workout_offering.kept_score_from([ws1, ws2])).to eq(ws2)
      end

      it "returns kept score for backward-compatible score_for" do
        workout_offering.workout_score_to_keep = :highest
        expect(workout_offering.score_for(user)).to eq(ws2)
      end

      it "returns nil for score_for when scores are empty without re-querying" do
        expect(workout_offering).to receive(:scores_for).with(user).once.and_return([])
        expect(workout_offering.score_for(user)).to be_nil
      end
    end

    describe "#can_start_new_attempt?" do
      it "returns true when user has remaining attempts and no active open score" do
        ws1 = double('WorkoutScore', id: 101, user_id: 1, workout_id: 5, attempt_number: 1, score: 70.0, closed?: true)
        allow(workout_offering).to receive(:workout_scores).and_return([ws1])
        expect(workout_offering.can_start_new_attempt?(user)).to be true
      end

      it "returns false when an active unclosed attempt is in progress" do
        ws1 = double('WorkoutScore', id: 101, user_id: 1, workout_id: 5, attempt_number: 1, score: 70.0, closed?: false)
        allow(workout_offering).to receive(:workout_scores).and_return([ws1])
        expect(workout_offering.can_start_new_attempt?(user)).to be false
      end

      it "returns false when all allowed attempts are exhausted" do
        ws1 = double('WorkoutScore', id: 101, user_id: 1, workout_id: 5, attempt_number: 1, score: 70.0, closed?: true)
        ws2 = double('WorkoutScore', id: 102, user_id: 1, workout_id: 5, attempt_number: 2, score: 85.0, closed?: true)
        allow(workout_offering).to receive(:workout_scores).and_return([ws1, ws2])
        expect(workout_offering.can_start_new_attempt?(user)).to be false
      end

      it "returns true when workout_attempt_limit is nil (unlimited attempts)" do
        workout_offering.workout_attempt_limit = nil
        ws1 = double('WorkoutScore', id: 101, user_id: 1, workout_id: 5, attempt_number: 1, score: 70.0, closed?: true)
        ws2 = double('WorkoutScore', id: 102, user_id: 1, workout_id: 5, attempt_number: 2, score: 85.0, closed?: true)
        allow(workout_offering).to receive(:workout_scores).and_return([ws1, ws2])
        expect(workout_offering.can_start_new_attempt?(user)).to be true
      end

      it "enforces attempt limits for course staff members" do
        allow(workout_offering.course_offering).to receive(:is_staff?).with(user).and_return(true)
        workout_offering.workout_attempt_limit = 1
        ws1 = double('WorkoutScore', id: 101, user_id: 1, workout_id: 5, attempt_number: 1, score: 70.0, closed?: true)
        allow(workout_offering).to receive(:workout_scores).and_return([ws1])
        expect(workout_offering.can_start_new_attempt?(user)).to be false
      end

      it "allows course staff members to start attempt 1 even if not enrolled or unpublished" do
        allow(workout_offering.course_offering).to receive(:is_staff?).with(user).and_return(true)
        allow(workout_offering.course_offering).to receive(:is_enrolled?).with(user).and_return(false)
        workout_offering.published = false
        workout_offering.workout_attempt_limit = 1
        allow(workout_offering).to receive(:workout_scores).and_return([])
        expect(workout_offering.can_start_new_attempt?(user)).to be true
      end
    end
  end

  describe "workout_policy dual-bitmask integration" do
    let(:offering) { WorkoutOffering.new(policy_values: 2048, policy_mask: 4095) }

    it "exposes policy attributes through workout_policy value object" do
      expect(offering.workout_policy.see_answers).to be true
      expect(offering.workout_policy.invisible_before_review).to be false
      expect(offering.show_feedback?).to be true
    end

    it "syncs mutations on workout_policy back to policy_values and policy_mask" do
      offering.workout_policy.hide_feedback_before_finish = true
      offering.workout_policy.see_answers = false
      offering.send(:sync_workout_policy)

      expect(offering.policy_values & WorkoutPolicy::FLAGS[:hide_feedback_before_finish]).not_to eq(0)
      expect(offering.policy_values & WorkoutPolicy::FLAGS[:see_answers]).to eq(0)
      expect(offering.show_feedback?).to be false
    end

    it "supports assigning a WorkoutPolicy instance directly" do
      new_policy = WorkoutPolicy.new
      new_policy.invisible_before_review = true
      offering.workout_policy = new_policy

      expect(offering.policy_values).to eq(new_policy.values)
      expect(offering.policy_mask).to eq(new_policy.mask)
      expect(offering.workout_policy.invisible_before_review).to be true
    end

    it "correctly filters invisible_before_review in visible_to_students SQL scope" do
      vis_sql = WorkoutOffering.visible_to_students.to_sql
      expect(vis_sql).to include("policy_mask & 128")
      expect(vis_sql).to include("policy_values & 128")
    end
  end

  describe "validation: time_limit_required_for_multiple_attempts" do
    let(:workout) { FactoryBot.build_stubbed(:workout) }
    let(:course_offering) { FactoryBot.build_stubbed(:course_offering) }

    it "is invalid if workout_attempt_limit allows multiple attempts and time_limit is blank" do
      wo = WorkoutOffering.new(
        workout: workout,
        course_offering: course_offering,
        workout_attempt_limit: 2,
        time_limit: nil
      )
      expect(wo).not_to be_valid
      expect(wo.errors[:time_limit]).to include('is required when multiple workout attempts are allowed')
    end

    it "is invalid if workout_attempt_limit is nil (unlimited) and time_limit is <= 0" do
      wo = WorkoutOffering.new(
        workout: workout,
        course_offering: course_offering,
        workout_attempt_limit: nil,
        time_limit: 0
      )
      expect(wo).not_to be_valid
      expect(wo.errors[:time_limit]).to include('is required when multiple workout attempts are allowed')
    end

    it "is valid if workout_attempt_limit allows multiple attempts and time_limit is positive" do
      wo = WorkoutOffering.new(
        workout: workout,
        course_offering: course_offering,
        workout_attempt_limit: 2,
        time_limit: 30
      )
      wo.valid?
      expect(wo.errors[:time_limit]).to be_empty
    end

    it "is valid if workout_attempt_limit is 1 (single attempt) even without time_limit" do
      wo = WorkoutOffering.new(
        workout: workout,
        course_offering: course_offering,
        workout_attempt_limit: 1,
        time_limit: nil
      )
      wo.valid?
      expect(wo.errors[:time_limit]).to be_empty
    end
  end

  describe ".export_exercise_scores_csv" do
    let(:course) { FactoryBot.build_stubbed(:course, id: 1, number: 'CS 1114', name: 'Intro to Software Design') }
    let(:term) { FactoryBot.build_stubbed(:term, id: 2, season: 300, year: 2026, slug: 'fall2026') }
    let(:course_offering) { FactoryBot.build_stubbed(:course_offering, id: 10, course: course, term: term, label: 'MWF 9:05') }
    let(:workout) { FactoryBot.build_stubbed(:workout, id: 5, name: 'Lab 1') }
    let(:workout_offering) { FactoryBot.build_stubbed(:workout_offering, id: 20, course_offering: course_offering, workout: workout) }
    let(:student) { FactoryBot.build_stubbed(:user, id: 100, email: 'student@vt.edu') }

    let(:ex1) { FactoryBot.build_stubbed(:exercise, id: 101, name: 'Ex 1', experience: 10) }
    let(:ex2) { FactoryBot.build_stubbed(:exercise, id: 102, name: 'Ex 2', experience: 10) }

    let(:ev1) { FactoryBot.build_stubbed(:exercise_version, id: 201, exercise_id: 101) }

    it "exports one row per WorkoutScore with leftmost metadata, all pool candidates, and IRT metrics" do
      require 'csv'
      allow(term).to receive(:display_name).and_return('Fall 2026')
      allow(workout).to receive(:exercise_pools).and_return(double(any?: false))
      allow(workout).to receive(:exercises).and_return([ex1, ex2])
      allow(workout).to receive(:exercise_workouts).and_return([])

      t0 = Time.zone.parse('2026-10-01 10:00:00')
      t1 = Time.zone.parse('2026-10-01 10:01:00')
      t2 = Time.zone.parse('2026-10-01 10:03:30')

      cpa2 = CodingPromptAnswer.new(id: 502, error: 'NullPointerException')
      pa2 = double('PromptAnswer', actable_type: 'CodingPromptAnswer', actable_id: 502, specific: cpa2)

      att1 = Attempt.new(id: 301, user: student, exercise_version: ev1, score: 0.0, submit_time: t1)
      allow(att1).to receive(:prompt_answers).and_return([])
      att2 = Attempt.new(id: 302, user: student, exercise_version: ev1, score: 10.0, submit_time: t2)
      allow(att2).to receive(:prompt_answers).and_return([pa2])

      wse1 = double('WorkoutScoreExercise', exercise_id: 101, points: 10.0)
      ws = FactoryBot.build_stubbed(
        :workout_score,
        id: 401,
        workout_offering: workout_offering,
        workout: workout,
        user: student,
        user_id: student.id,
        attempt_number: 1,
        score: 10.0,
        started_at: t0,
        completed_at: t2,
        last_attempted_at: t2
      )
      allow(ws).to receive(:workout_score_exercises).and_return([wse1])
      allow(ws).to receive(:attempts).and_return([att1, att2])
      allow(ws).to receive(:scored_attempts).and_return([att2])
      allow(ws).to receive(:read_attribute).with(:started_at).and_return(t0)

      ws_rel = double('WorkoutScoreRelation')
      allow(WorkoutScore).to receive(:where).with(workout_offering_id: [20]).and_return(ws_rel)
      allow(ws_rel).to receive(:includes).and_return(ws_rel)
      allow(ws_rel).to receive(:order).and_return([ws])

      tcr_rel = double('TestCaseResultRelation')
      allow(TestCaseResult).to receive(:where).with(coding_prompt_answer_id: [502]).and_return(tcr_rel)
      allow(tcr_rel).to receive(:group).with(:coding_prompt_answer_id).and_return(tcr_rel)
      allow(tcr_rel).to receive(:pluck).and_return([[502, 4, 3]])

      csv_str = WorkoutOffering.export_exercise_scores_csv([workout_offering], workout)
      rows = CSV.parse(csv_str, headers: true)

      expect(rows.size).to eq(1)
      row = rows.first

      expect(row['course']).to eq('CS 1114')
      expect(row['term']).to eq('Fall 2026')
      expect(row['section']).to eq('MWF 9:05')
      expect(row['workout']).to eq('Lab 1')
      expect(row['user_id']).to eq('100')
      expect(row['email']).to eq('student@vt.edu')
      expect(row['workout_score_id']).to eq('401')
      expect(row['workout_attempt_number']).to eq('1')
      expect(row['workout_score']).to eq('10.0')
      expect(row['workout_max_points']).to eq('10.0')
      expect(row['workout_started_at']).to eq(t0.iso8601)
      expect(row['workout_finished_at']).to eq(t2.iso8601)

      # Assigned exercise (ex_101)
      expect(row['ex_101_assigned']).to eq('1')
      expect(row['ex_101_max_points']).to eq('10.0')
      expect(row['ex_101_score']).to eq('10.0')
      expect(row['ex_101_correct']).to eq('1')
      expect(row['ex_101_first_attempt_score']).to eq('0.0')
      expect(row['ex_101_first_attempt_correct']).to eq('0')
      expect(row['ex_101_attempts']).to eq('2')
      expect(row['ex_101_first_attempt_time']).to eq(t1.iso8601)
      expect(row['ex_101_finish_time']).to eq(t2.iso8601)
      expect(row['ex_101_time_spent']).to eq('150.0')
      expect(row['ex_101_exercise_version_id']).to eq('201')
      expect(row['ex_101_tests_passed']).to eq('3')
      expect(row['ex_101_tests_total']).to eq('4')
      expect(row['ex_101_error']).to eq('NullPointerException')

      # Unassigned pool candidate (ex_102)
      expect(row['ex_102_assigned']).to eq('0')
      expect(row['ex_102_score']).to be_nil
      expect(row['ex_102_attempts']).to be_nil
      expect(row['ex_102_error']).to be_nil
    end
  end
end

