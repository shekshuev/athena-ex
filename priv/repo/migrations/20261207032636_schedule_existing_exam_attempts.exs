defmodule Athena.Repo.Migrations.ScheduleExistingExamAttempts do
  use Ecto.Migration

  def up do
    execute """
    INSERT INTO oban_jobs (state, queue, worker, args, meta, max_attempts, scheduled_at)
    SELECT 'scheduled', 'default', 'Athena.Learning.Workers.FinalizeExam',
           jsonb_build_object('submission_id', s.id), '{"exam_deadline_backfill":true}', 10,
           s.expires_at
    FROM submissions s
    JOIN blocks b ON b.id = s.block_id
    WHERE s.parent_submission_id IS NULL
      AND s.origin = 'regular'
      AND s.status IN ('pending', 'draft')
      AND s.expires_at IS NOT NULL
      AND (s.content->>'type' IN ('quiz_exam', 'ticket_exam') OR b.type IN ('quiz_exam', 'ticket_exam'))
    """
  end

  def down do
    execute """
    DELETE FROM oban_jobs
    WHERE worker = 'Athena.Learning.Workers.FinalizeExam'
      AND meta @> '{"exam_deadline_backfill":true}'
      AND state IN ('scheduled', 'available', 'retryable')
    """
  end
end
