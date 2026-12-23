BEGIN;
DO $qa$
DECLARE s uuid; u uuid:=gen_random_uuid(); v uuid:=gen_random_uuid(); e text:='orbit-tableqa-'||u||'@example.invalid'; f text:='orbit-noaccess-'||v||'@example.invalid'; actor record; rel text; n bigint; tested integer:=0; prior jsonb; rev bigint;
BEGIN
 SELECT payload,revision INTO prior,rev FROM public.orbit_workspace WHERE id='main';
 INSERT INTO orbit_tenant_internal.subsidiaries(name) VALUES('Direct table QA '||u) RETURNING id INTO s;
 INSERT INTO orbit_tenant_internal.identities(email,display_name,auth_user_id) VALUES(e,'Scoped QA CEO',u);
 INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,executive_role,active,member_slot) VALUES(s,e,'admin','ceo',true,1);
 UPDATE orbit_tenant_internal.subsidiaries SET status='active' WHERE id=s;
 UPDATE orbit_tenant_internal.workspace_snapshots SET activated_at=now() WHERE subsidiary_id=s;
 IF EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace WHERE c.relkind IN('r','p') AND ns.nspname IN ('public','orbit_tenant_internal','orbit_internal','orbit_private','orbit_activity_internal','orbit_edit_internal') AND NOT c.relrowsecurity) THEN RAISE EXCEPTION 'RLS absent';END IF;
 IF EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace WHERE c.relkind IN('r','p') AND ns.nspname IN ('orbit_tenant_internal','orbit_internal','orbit_private','orbit_activity_internal','orbit_edit_internal') AND (has_any_column_privilege('authenticated',c.oid,'SELECT,INSERT,UPDATE,REFERENCES') OR has_table_privilege('authenticated',c.oid,'DELETE,TRUNCATE,TRIGGER') OR has_any_column_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,REFERENCES') OR has_table_privilege('anon',c.oid,'DELETE,TRUNCATE,TRIGGER'))) THEN RAISE EXCEPTION 'Private direct grant';END IF;
 FOREACH rel IN ARRAY ARRAY['orbit_allowed_emails','orbit_cookie_ledger','orbit_customer_insights','orbit_decisions','orbit_direction_commitments','orbit_direction_outcomes','orbit_document_versions','orbit_documents','orbit_edition_library','orbit_google_events','orbit_harvest_credits','orbit_intray','orbit_meeting_decisions','orbit_milestones','orbit_organisation','orbit_persona_drafts','orbit_process_metrics','orbit_projects','orbit_risks','orbit_scenarios','orbit_workpack_links','orbit_workspace']
 LOOP
  IF has_any_column_privilege('anon','public.'||rel,'SELECT') THEN RAISE EXCEPTION 'Anonymous read grant %',rel;END IF;
  FOR actor IN SELECT * FROM (VALUES (u,e),(v,f)) AS a(uid,email)
  LOOP
   PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor.uid,'email',actor.email,'role','authenticated')::text,true);
   EXECUTE 'SET LOCAL ROLE authenticated';
   EXECUTE format('SELECT count(*) FROM public.%I',rel) INTO n;
   EXECUTE 'RESET ROLE';
   IF n<>0 THEN RAISE EXCEPTION 'Legacy direct table visible: % (% rows)',rel,n;END IF;
   tested:=tested+1;
  END LOOP;
 END LOOP;
 IF tested<>44 THEN RAISE EXCEPTION 'Unexpected test coverage';END IF;
 IF (SELECT count(*) FROM pg_class c JOIN pg_namespace ns ON ns.oid=c.relnamespace WHERE c.relkind IN('r','p') AND ns.nspname='public' AND has_any_column_privilege('authenticated',c.oid,'SELECT'))<>22 THEN RAISE EXCEPTION 'Public read inventory changed';END IF;
 IF (SELECT payload FROM public.orbit_workspace WHERE id='main') IS DISTINCT FROM prior OR (SELECT revision FROM public.orbit_workspace WHERE id='main')<>rev THEN RAISE EXCEPTION 'Legacy data changed';END IF;
END $qa$;
ROLLBACK;
SELECT 'PASS: 22 public table read surfaces x 2 unauthorised identities; 22 anonymous grants absent; RLS enabled and no direct private table grants; preserved legacy workspace' AS result;
