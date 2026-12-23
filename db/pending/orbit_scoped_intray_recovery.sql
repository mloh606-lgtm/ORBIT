-- Additive, scoped operational registers; no changes to legacy NexPipo tables or RPCs.
CREATE TABLE orbit_tenant_internal.intray_requests(
 subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.subsidiaries(id),
 id uuid NOT NULL, title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 200),
 description text NOT NULL DEFAULT '' CHECK(length(description)<=10000),
 start_date date, due_date date, status text NOT NULL DEFAULT 'In-tray' CHECK(status IN ('In-tray','Organised','Retired')),
 activity_id text, created_by uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now(), version bigint NOT NULL DEFAULT 0,
 retirement_reason text, retired_by uuid,
 PRIMARY KEY(subsidiary_id,id), UNIQUE(subsidiary_id,activity_id),
 CHECK(start_date IS NULL OR due_date IS NULL OR start_date<=due_date),
 CHECK((status='Organised')=(activity_id IS NOT NULL)),
 CHECK(status<>'Retired' OR (retired_by IS NOT NULL AND length(btrim(retirement_reason)) BETWEEN 20 AND 2000))
);
ALTER TABLE orbit_tenant_internal.intray_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.intray_requests FROM PUBLIC,anon,authenticated;
CREATE INDEX intray_requests_scope_order ON orbit_tenant_internal.intray_requests(subsidiary_id,created_at DESC,id);

CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_intray(p_subsidiary uuid,p_action text,p_id uuid DEFAULT NULL,p_version bigint DEFAULT NULL,p_revision bigint DEFAULT NULL,p_fields jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $$
DECLARE a record;actor record;w record;t orbit_tenant_internal.intray_requests%rowtype; mid text; lead text; co text; customer text;project text;start_on date;due_on date;title text;description text;notes text;act jsonb;newp jsonb;nextrev bigint;rows jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='active';
 IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary);
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id),'[]') INTO rows FROM (SELECT q.id,q.title,q.description,q.start_date,q.due_date,q.status,q.activity_id,q.created_at,q.updated_at,q.version,q.retirement_reason FROM orbit_tenant_internal.intray_requests q WHERE q.subsidiary_id=p_subsidiary ORDER BY q.created_at DESC,q.id LIMIT 1001) r;
  IF jsonb_array_length(rows)>1000 THEN RAISE EXCEPTION 'In-tray exceeds display limit; contact administrator';END IF;
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'records',rows,'can_drop',a.persona='admin' AND a.executive_role IN ('ceo','coo'),'can_route',a.persona='admin');
 END IF;
 IF p_action IS NULL OR p_action NOT IN ('drop','route','retire') OR p_id IS NULL OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid In-tray command' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 IF actor.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 -- Lock the same snapshot before request rows for every mutation, including executive drops.
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable' USING ERRCODE='42501';END IF;
 IF p_action='drop' THEN
  IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email') AND m.active AND m.persona='admin' AND m.executive_role IN ('ceo','coo')) THEN RAISE EXCEPTION 'Executive appointment required' USING ERRCODE='42501';END IF;
  title:=btrim(p_fields->>'title');description:=coalesce(p_fields->>'description','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;
  IF title IS NULL OR length(title) NOT BETWEEN 1 AND 200 OR length(description)>10000 OR (start_on IS NOT NULL AND due_on IS NOT NULL AND start_on>due_on) THEN RAISE EXCEPTION 'Invalid request' USING ERRCODE='22023';END IF;
  INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,description,start_date,due_date,created_by) VALUES(p_subsidiary,p_id,title,description,start_on,due_on,auth.uid()) ON CONFLICT(subsidiary_id,id) DO NOTHING;
  SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
  IF t.created_by IS DISTINCT FROM auth.uid() OR t.title IS DISTINCT FROM title OR t.description IS DISTINCT FROM description OR t.start_date IS DISTINCT FROM start_on OR t.due_date IS DISTINCT FROM due_on THEN RAISE EXCEPTION 'Request identifier already used' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable' USING ERRCODE='42501';END IF;
  IF p_version IS DISTINCT FROM t.version OR p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'Request or workspace changed; reload' USING ERRCODE='40001';END IF;
  IF t.status<>'In-tray' THEN RAISE EXCEPTION 'Request already organised or retired' USING ERRCODE='22023';END IF;
  IF p_action='retire' THEN
   notes:=btrim(p_fields->>'reason');
   IF notes IS NULL OR length(notes) NOT BETWEEN 20 AND 2000 THEN RAISE EXCEPTION 'Retirement reason required (20–2000 characters)' USING ERRCODE='22023';END IF;
   UPDATE orbit_tenant_internal.intray_requests SET status='Retired',retirement_reason=notes,retired_by=auth.uid(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  ELSE
   lead:=p_fields->>'lead';co:=coalesce(p_fields->>'co_lead','');customer:=coalesce(p_fields->>'customer','');project:=coalesce(p_fields->>'project','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;notes:=coalesce(p_fields->>'notes','');
   IF lead IS NULL OR lead=co OR start_on IS NULL OR due_on IS NULL OR start_on>due_on OR length(notes)>10000 THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
   IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=lead FOR SHARE OF m,i) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=co FOR SHARE OF m,i)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   IF customer<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'customers') x WHERE x->>'id'=customer) THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE='42501';END IF;
   IF project<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(w.payload->'projects','[]')) x WHERE x->>'id'=project AND x->>'status' NOT IN ('Archived','Done','Cancelled')) THEN RAISE EXCEPTION 'Project unavailable' USING ERRCODE='42501';END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'='tray_'||p_id::text OR x->>'sourceIntrayId'=p_id::text) THEN RAISE EXCEPTION 'Request already linked; review existing activity' USING ERRCODE='40001';END IF;
   act:=jsonb_build_object('id','tray_'||p_id::text,'sourceIntrayId',p_id::text,'source','FOREWARD','title',t.title,'createdBy',mid,'assignedBy',mid,'ownerId',lead,'coLeadId',co,'type','To-do','date',due_on::text,'startDate',start_on::text,'time','','status','Planned','stage','To do','priority','Normal','notes',concat_ws(chr(10),nullif(t.description,''),nullif(notes,'')),'customerId',customer,'projectId',project,'createdAt',now(),'storyPoints',2,'progress',0,'sprintId','','dependsOn','','blocked',false,'location','','checklist','[]'::jsonb);
   newp:=jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(act));
   IF pg_column_size(newp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
   UPDATE orbit_tenant_internal.workspace_snapshots SET payload=newp,revision=revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO nextrev;
   UPDATE orbit_tenant_internal.intray_requests SET status='Organised',activity_id=act->>'id',version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  END IF;
 END IF;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'intray_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'version',t.version));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'activity_id',t.activity_id,'version',t.version,'revision',coalesce(nextrev,w.revision));
END $$;
CREATE OR REPLACE FUNCTION public.orbit_scoped_intray_v4(p_subsidiary uuid,p_action text,p_id uuid DEFAULT NULL,p_version bigint DEFAULT NULL,p_revision bigint DEFAULT NULL,p_fields jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $$ SELECT orbit_tenant_internal.scoped_intray(p_subsidiary,p_action,p_id,p_version,p_revision,p_fields) $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.scoped_intray(uuid,text,uuid,bigint,bigint,jsonb),public.orbit_scoped_intray_v4(uuid,text,uuid,bigint,bigint,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.scoped_intray(uuid,text,uuid,bigint,bigint,jsonb),public.orbit_scoped_intray_v4(uuid,text,uuid,bigint,bigint,jsonb) TO authenticated;

-- Capture previous scoped snapshots only. Retain protected checkpoints; cap unprotected histories.
CREATE TABLE orbit_tenant_internal.workspace_history(
 subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.subsidiaries(id),revision bigint NOT NULL,
 payload jsonb NOT NULL,saved_at timestamptz NOT NULL DEFAULT now(),protected boolean NOT NULL DEFAULT false,
 PRIMARY KEY(subsidiary_id,revision)
);
ALTER TABLE orbit_tenant_internal.workspace_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.workspace_history FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.capture_scoped_history() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 IF OLD.activated_at IS NOT NULL AND NEW.revision>OLD.revision AND OLD.payload IS DISTINCT FROM NEW.payload AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=OLD.subsidiary_id AND s.status='active') THEN
  INSERT INTO orbit_tenant_internal.workspace_history(subsidiary_id,revision,payload) VALUES(OLD.subsidiary_id,OLD.revision,OLD.payload) ON CONFLICT DO NOTHING;
  DELETE FROM orbit_tenant_internal.workspace_history h WHERE h.subsidiary_id=OLD.subsidiary_id AND NOT h.protected AND h.revision IN
   (SELECT x.revision FROM orbit_tenant_internal.workspace_history x WHERE x.subsidiary_id=OLD.subsidiary_id AND NOT x.protected ORDER BY x.revision DESC OFFSET 50);
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.capture_scoped_history() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_scoped_recovery_history AFTER UPDATE OF payload,revision ON orbit_tenant_internal.workspace_snapshots FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.capture_scoped_history();

-- Restore only recoverable collections. Reject any operation that would rewrite
-- activity lifecycle, provenance, receipts, protected links or active edit locks.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.recovery_candidate(p_sid uuid,p_current jsonb,p_target jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE k text; nextp jsonb:=p_current; a jsonb;b jsonb;
 mutable text[]:=ARRAY['title','type','customerId','startDate','date','time','priority','storyPoints','location','notes'];
BEGIN
 FOR k IN SELECT unnest(ARRAY['customers','activities','notes']) LOOP
  IF jsonb_typeof(p_target->k) IS DISTINCT FROM 'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x WHERE jsonb_typeof(x) IS DISTINCT FROM 'object' OR coalesce(x->>'id','')!~'^[A-Za-z0-9_-]{1,200}$') OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x GROUP BY x->>'id' HAVING count(*)>1) THEN RAISE EXCEPTION 'Invalid recovery collection';END IF;
  nextp:=jsonb_set(nextp,ARRAY[k],p_target->k);
 END LOOP;
 FOR a,b IN SELECT x.v,y.v FROM jsonb_array_elements(p_current->'activities') x(v) FULL JOIN jsonb_array_elements(nextp->'activities') y(v) ON x.v->>'id'=y.v->>'id' WHERE x.v IS DISTINCT FROM y.v LOOP
  IF a IS NOT NULL AND b IS NOT NULL THEN
   IF a-mutable IS DISTINCT FROM b-mutable THEN RAISE EXCEPTION 'Restore would alter protected activity lifecycle, links or history';END IF;
  ELSE
   RAISE EXCEPTION 'Restore would add or remove an activity; use the authorised activity lifecycle instead';
  END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests r WHERE r.subsidiary_id=p_sid AND r.status='Organised' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE x->>'id'=r.activity_id AND x->>'sourceIntrayId'=r.id::text)) THEN RAISE EXCEPTION 'Restore would break In-tray links';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE coalesce(x->>'title','')='' OR coalesce(x->>'date','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR (coalesce(x->>'customerId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') c WHERE c->>'id'=x->>'customerId')) OR (coalesce(x->>'projectId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(p_current->'projects','[]')) p WHERE p->>'id'=x->>'projectId')) OR EXISTS(SELECT 1 FROM unnest(ARRAY['ownerId','coLeadId','createdBy','assignedBy']) field WHERE coalesce(x->>field,'')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_current->'members') m WHERE m->>'id'=x->>field))) THEN RAISE EXCEPTION 'Restore would introduce invalid references';END IF;
 FOR b IN SELECT value FROM jsonb_array_elements(nextp->'activities') LOOP PERFORM (b->>'date')::date;END LOOP;
 IF pg_column_size(nextp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
 RETURN nextp;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.recovery_candidate(uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_recovery(p_subsidiary uuid,p_action text,p_revision bigint DEFAULT NULL,p_expected bigint DEFAULT NULL,p_confirm text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $$
DECLARE a record;w record;target jsonb;nextp jsonb;result jsonb;n bigint;
BEGIN
 SELECT * INTO STRICT a FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 IF a.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable' USING ERRCODE='42501';END IF;
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('revision',h.revision,'saved_at',h.saved_at,'protected',h.protected,'activities',jsonb_array_length(h.payload->'activities')) ORDER BY h.revision DESC),'[]') INTO result FROM orbit_tenant_internal.workspace_history h WHERE h.subsidiary_id=p_subsidiary;
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'current_revision',w.revision,'snapshots',result);
 END IF;
 IF p_action='export' THEN
  SELECT payload INTO target FROM orbit_tenant_internal.workspace_history WHERE subsidiary_id=p_subsidiary AND revision=p_revision;
  IF NOT FOUND THEN RAISE EXCEPTION 'Snapshot unavailable';END IF;
  INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(a.email,'recovery_export',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',p_revision));
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'revision',p_revision,'payload',target);
 END IF;
 IF p_expected IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'Workspace changed; refresh' USING ERRCODE='40001';END IF;
 IF p_action='checkpoint' THEN
  IF p_confirm IS DISTINCT FROM 'PROTECT CURRENT' THEN RAISE EXCEPTION 'Confirmation required';END IF;
  IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_history WHERE subsidiary_id=p_subsidiary AND revision=w.revision AND protected) AND (SELECT count(*) FROM orbit_tenant_internal.workspace_history WHERE subsidiary_id=p_subsidiary AND protected)>=3 THEN RAISE EXCEPTION 'Protected checkpoint limit reached';END IF;
  INSERT INTO orbit_tenant_internal.workspace_history(subsidiary_id,revision,payload,protected) VALUES(p_subsidiary,w.revision,w.payload,true) ON CONFLICT(subsidiary_id,revision) DO UPDATE SET protected=true;
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'protected_revision',w.revision);
 END IF;
 IF p_action IS NULL OR p_action NOT IN ('preview','restore') OR p_revision IS NULL THEN RAISE EXCEPTION 'Unknown recovery action';END IF;
 SELECT payload INTO target FROM orbit_tenant_internal.workspace_history WHERE subsidiary_id=p_subsidiary AND revision=p_revision;
 IF NOT FOUND THEN RAISE EXCEPTION 'Snapshot unavailable';END IF;
 nextp:=orbit_tenant_internal.recovery_candidate(p_subsidiary,w.payload,target);
 IF p_action='preview' THEN RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'current_revision',w.revision,'target_revision',p_revision,'activities_before',jsonb_array_length(w.payload->'activities'),'activities_after',jsonb_array_length(nextp->'activities'),'customers_before',jsonb_array_length(w.payload->'customers'),'customers_after',jsonb_array_length(nextp->'customers'));END IF;
 IF p_confirm IS DISTINCT FROM 'RESTORE '||p_revision::text THEN RAISE EXCEPTION 'Confirmation required';END IF;
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_leases l WHERE l.subsidiary_id=p_subsidiary AND l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'Close active editing leases before restoring';END IF;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_history WHERE subsidiary_id=p_subsidiary AND revision=w.revision AND protected) AND (SELECT count(*) FROM orbit_tenant_internal.workspace_history WHERE subsidiary_id=p_subsidiary AND protected)>=3 THEN RAISE EXCEPTION 'Protected checkpoint limit reached; export before reviewing retention';END IF;
 INSERT INTO orbit_tenant_internal.workspace_history(subsidiary_id,revision,payload,protected) VALUES(p_subsidiary,w.revision,w.payload,true) ON CONFLICT(subsidiary_id,revision) DO UPDATE SET protected=true;
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=nextp,revision=revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO n;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(a.email,'recovery_restore',jsonb_build_object('subsidiary_id',p_subsidiary,'restored_revision',p_revision,'new_revision',n,'safety_revision',w.revision));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'restored_revision',p_revision,'new_revision',n,'safety_revision',w.revision);
END $$;
CREATE OR REPLACE FUNCTION public.orbit_scoped_recovery_v4(p_subsidiary uuid,p_action text,p_revision bigint DEFAULT NULL,p_expected bigint DEFAULT NULL,p_confirm text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $$ SELECT orbit_tenant_internal.scoped_recovery(p_subsidiary,p_action,p_revision,p_expected,p_confirm) $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.scoped_recovery(uuid,text,bigint,bigint,text),public.orbit_scoped_recovery_v4(uuid,text,bigint,bigint,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.scoped_recovery(uuid,text,bigint,bigint,text),public.orbit_scoped_recovery_v4(uuid,text,bigint,bigint,text) TO authenticated;

-- Preserve routed request provenance even for older scoped write endpoints.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.guard_scoped_intray_links() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests r WHERE r.subsidiary_id=NEW.subsidiary_id AND r.status='Organised'
 AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(NEW.payload->'activities') a WHERE a->>'id'=r.activity_id AND a->>'sourceIntrayId'=r.id::text)) THEN
  RAISE EXCEPTION 'In-tray provenance must be retained' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.guard_scoped_intray_links() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_scoped_intray_links BEFORE UPDATE OF payload ON orbit_tenant_internal.workspace_snapshots FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.guard_scoped_intray_links();
