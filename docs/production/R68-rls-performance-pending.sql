-- R6.8 candidate: NOT APPLIED. Each change only wraps session-constant auth calls.
-- No changes to roles, policy type, command, existing comparison operators or row scopes.
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=public,pg_catalog;
ALTER POLICY "orbit_access_read_own" ON public."orbit_allowed_emails" USING (((email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND ((SELECT auth.uid()) IS NOT NULL)));
ALTER POLICY "orbit_cookie_ledger_read" ON public."orbit_cookie_ledger" USING ((EXISTS ( SELECT 1
   FROM orbit_allowed_emails m
  WHERE ((m.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND m.is_active))));
ALTER POLICY "orbit_admin_delete" ON public."orbit_customer_insights" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_insert" ON public."orbit_customer_insights" WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_read" ON public."orbit_customer_insights" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_update" ON public."orbit_customer_insights" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_admin_delete" ON public."orbit_decisions" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_insert" ON public."orbit_decisions" WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_read" ON public."orbit_decisions" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_update" ON public."orbit_decisions" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_commitment_read" ON public."orbit_direction_commitments" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active)))));
ALTER POLICY "outcome_read" ON public."orbit_direction_outcomes" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails
  WHERE ((orbit_allowed_emails.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND orbit_allowed_emails.is_active)))));
ALTER POLICY "orbit_observer_no_version_insert" ON public."orbit_document_versions" WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role <> 'observer'::text))))));
ALTER POLICY "orbit_version_add" ON public."orbit_document_versions" WITH CHECK (((uploaded_by = (SELECT auth.uid())) AND (EXISTS ( SELECT 1
   FROM orbit_documents d
  WHERE ((d.id = orbit_document_versions.document_id) AND (d.owner_id = (SELECT auth.uid()))))) AND (EXISTS ( SELECT 1
   FROM storage.objects o
  WHERE ((o.bucket_id = 'orbit-library'::text) AND (o.name = orbit_document_versions.object_path))))));
ALTER POLICY "orbit_version_path_guard" ON public."orbit_document_versions" WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (split_part(object_path, '/'::text, 1) = (document_id)::text) AND (length(split_part(object_path, '/'::text, 2)) > 0)));
ALTER POLICY "orbit_doc_add" ON public."orbit_documents" WITH CHECK (((owner_id = (SELECT auth.uid())) AND (uploaded_by = (SELECT auth.uid())) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails m
  WHERE ((m.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND m.is_active)))));
ALTER POLICY "orbit_doc_edit" ON public."orbit_documents" USING (((owner_id = (SELECT auth.uid())) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails m
  WHERE ((m.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND m.is_active))))) WITH CHECK (((owner_id = (SELECT auth.uid())) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails m
  WHERE ((m.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND m.is_active)))));
ALTER POLICY "orbit_doc_read" ON public."orbit_documents" USING (((EXISTS ( SELECT 1
   FROM orbit_allowed_emails m
  WHERE ((m.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND m.is_active))) AND ((visibility = 'Team'::text) OR (owner_id = (SELECT auth.uid())))));
ALTER POLICY "orbit_observer_no_document_insert" ON public."orbit_documents" WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role <> 'observer'::text))))));
ALTER POLICY "orbit_observer_no_document_update" ON public."orbit_documents" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role <> 'observer'::text)))))) WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role <> 'observer'::text))))));
ALTER POLICY "edition_insert" ON public."orbit_edition_library" WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (created_by = (SELECT auth.uid())) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "edition_read" ON public."orbit_edition_library" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_calendar_coordinator_only" ON public."orbit_google_events" USING ((EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = ANY (ARRAY['admin'::text, 'lead'::text, 'pm'::text])))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = ANY (ARRAY['admin'::text, 'lead'::text, 'pm'::text]))))));
ALTER POLICY "orbit_google_events_team_read" ON public."orbit_google_events" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active)))));
ALTER POLICY "harvest_credit_read" ON public."orbit_harvest_credits" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active)))));
ALTER POLICY "orbit_intray_insert_admin" ON public."orbit_intray" WITH CHECK (((created_by = ( SELECT auth.uid() AS uid)) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_intray_select_active" ON public."orbit_intray" USING ((EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true)))));
ALTER POLICY "orbit_intray_update_admin" ON public."orbit_intray" USING ((EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))));
ALTER POLICY "meeting_decision_read" ON public."orbit_meeting_decisions" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails
  WHERE ((orbit_allowed_emails.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND orbit_allowed_emails.is_active)))));
ALTER POLICY "orbit_admin_delete" ON public."orbit_milestones" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_insert" ON public."orbit_milestones" WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_read" ON public."orbit_milestones" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_update" ON public."orbit_milestones" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "organisation_edit" ON public."orbit_organisation" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text)))))) WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "organisation_read" ON public."orbit_organisation" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active)))));
ALTER POLICY "orbit_admin_persona_drafts" ON public."orbit_persona_drafts" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text)))))) WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_admin_delete" ON public."orbit_process_metrics" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_insert" ON public."orbit_process_metrics" WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_read" ON public."orbit_process_metrics" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_update" ON public."orbit_process_metrics" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_admin_delete" ON public."orbit_projects" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_google_project_names_read" ON public."orbit_projects" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active)))));
ALTER POLICY "orbit_member_insert" ON public."orbit_projects" WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_read" ON public."orbit_projects" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_update" ON public."orbit_projects" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_admin_delete" ON public."orbit_risks" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_insert" ON public."orbit_risks" WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_read" ON public."orbit_risks" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_update" ON public."orbit_risks" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_admin_delete" ON public."orbit_scenarios" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_insert" ON public."orbit_scenarios" WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_read" ON public."orbit_scenarios" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_member_update" ON public."orbit_scenarios" USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text)))))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND (a.is_active = true) AND (a.role = 'admin'::text))))));
ALTER POLICY "orbit_link_add" ON public."orbit_workpack_links" WITH CHECK (((linked_by = (SELECT auth.uid())) AND (EXISTS ( SELECT 1
   FROM orbit_documents d
  WHERE ((d.id = orbit_workpack_links.document_id) AND (d.visibility = 'Team'::text)))) AND (EXISTS ( SELECT 1
   FROM (orbit_workspace w
     CROSS JOIN LATERAL jsonb_array_elements((w.payload -> 'activities'::text)) a(value))
  WHERE ((w.id = 'main'::text) AND ((a.value ->> 'id'::text) = orbit_workpack_links.activity_id))))));
ALTER POLICY "orbit_link_remove" ON public."orbit_workpack_links" USING ((EXISTS ( SELECT 1
   FROM orbit_documents d
  WHERE ((d.id = orbit_workpack_links.document_id) AND ((d.owner_id = (SELECT auth.uid())) OR (orbit_workpack_links.linked_by = (SELECT auth.uid())))))));
ALTER POLICY "orbit_observer_no_link_delete" ON public."orbit_workpack_links" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role <> 'observer'::text))))));
ALTER POLICY "orbit_observer_no_link_insert" ON public."orbit_workpack_links" WITH CHECK ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active AND (a.role <> 'observer'::text))))));
ALTER POLICY "orbit_workspace_read" ON public."orbit_workspace" USING ((((SELECT auth.uid()) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM orbit_allowed_emails a
  WHERE ((a.email = lower(((SELECT auth.jwt()) ->> 'email'::text))) AND a.is_active)))));
