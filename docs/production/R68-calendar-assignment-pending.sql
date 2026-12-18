-- R6.8 candidate: NOT APPLIED. Existing restrictive policy alone does not allow UPDATE.
-- Existing column grants only permit customer_id, internal_notes, owner_slot, project_id.
-- This narrowly permits the same active coordinator roles; Google-owned fields remain ungranted.
CREATE POLICY orbit_calendar_coordinator_assignment
 ON public.orbit_google_events AS PERMISSIVE FOR UPDATE TO authenticated
 USING ((SELECT auth.uid()) IS NOT NULL AND EXISTS (SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower((SELECT auth.jwt())->>'email') AND a.is_active AND a.role IN ('admin','lead','pm')))
 WITH CHECK ((SELECT auth.uid()) IS NOT NULL AND EXISTS (SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower((SELECT auth.jwt())->>'email') AND a.is_active AND a.role IN ('admin','lead','pm')));
