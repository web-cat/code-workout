# == Schema Information
#
# Table name: exercise_workouts
#
#  id          :bigint           not null, primary key
#  points      :float(24)        default(1.0)
#  position    :integer          not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  exercise_id :bigint           not null
#  workout_id  :bigint           not null
#
# Indexes
#
#  exercise_workouts_exercise_id_fk  (exercise_id)
#  exercise_workouts_workout_id_fk   (workout_id)
#
# Foreign Keys
#
#  exercise_workouts_exercise_id_fk  (exercise_id => exercises.id)
#  exercise_workouts_workout_id_fk   (workout_id => workouts.id)
#  fk_rails_...                      (exercise_id => exercise_versions.id)
#  fk_rails_...                      (workout_id => workouts.id)
#

# =============================================================================
# Represents a many-to-many relationship between exercises and workouts,
# indicating which exercises are included in a given workout, and in
# what order.  The order is determined by "position", which starts at 1.
#
class ExerciseWorkout < ApplicationRecord

  #~ Relationships ............................................................

  belongs_to :exercise, inverse_of: :exercise_workouts
  belongs_to :workout, inverse_of: :exercise_workouts, touch: true
  acts_as_list scope: :workout


  #~ Validation ...............................................................

  validates :exercise, presence: true
  validates :workout, presence: true

  # Note: position should not be validated, since it is auto-updated in
  # a hook after validation.


  #~ Class methods ............................................................

end
