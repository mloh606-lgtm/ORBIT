-- Same shared operational record relation for document passports/versions.
-- One shared private physical bucket for new subsidiaries; no change to NexPipo bucket.
INSERT INTO storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
VALUES('orbit-subsidiary-library','orbit-subsidiary-library',false,26214400,ARRAY['application/octet-stream']);
CREATE TABLE orbit_tenant_internal.document_uploads(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.subsidiaries(id),
 document_id uuid NOT NULL, uploader uuid NOT NULL, slot smallint NOT NULL, object_path text NOT NULL UNIQUE,
 title text NOT NULL, filename text NOT NULL, size_bytes bigint NOT NULL CHECK(size_bytes BETWEEN 1 AND 26214400), notes text NOT NULL,
 version_no integer NOT NULL CHECK(version_no>0), expires_at timestamptz NOT NULL, finalized_at timestamptz
);
ALTER TABLE orbit_tenant_internal.document_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.document_uploads FROM PUBLIC,anon,authenticated;
CREATE INDEX orbit_document_uploads_doc ON orbit_tenant_internal.document_uploads(subsidiary_id,document_id,expires_at);
-- Called only by storage policies. Verify live, identity-bound access, not a path prefix alone.
CREATE FUNCTION orbit_tenant_internal.document_object_allowed(p_path text,p_write boolean) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT auth.uid() IS NOT NULL AND EXISTS(
 SELECT 1 FROM orbit_tenant_internal.document_uploads u
 JOIN orbit_tenant_internal.subsidiaries s ON s.id=u.subsidiary_id AND s.status='active'
 JOIN orbit_tenant_internal.workspace_snapshots w ON w.subsidiary_id=s.id AND w.activated_at IS NOT NULL
 JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id AND m.active
 JOIN orbit_tenant_internal.identities i ON i.email=m.email AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email')
 WHERE u.object_path=p_path AND
 CASE WHEN p_write THEN u.finalized_at IS NULL AND u.expires_at>statement_timestamp() AND u.uploader=auth.uid() AND u.slot=m.member_slot AND m.persona IN ('admin','lead','pm','member')
 ELSE u.finalized_at IS NOT NULL AND EXISTS(SELECT 1 FROM orbit_tenant_internal.operational_records r CROSS JOIN LATERAL jsonb_array_elements(coalesce(r.body->'versions','[]')) v WHERE r.subsidiary_id=s.id AND r.collection='privateDocuments' AND r.record_id=u.document_id::text AND v->>'objectPath'=u.object_path)
 END)
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.document_object_allowed(text,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.document_object_allowed(text,boolean) TO authenticated;
-- Existing legacy policies may be permissive for other buckets. Restrictive policies
-- make this bucket fail closed regardless of those policies; no impact on other buckets.
CREATE POLICY orbit_scoped_doc_read ON storage.objects FOR SELECT TO authenticated USING(bucket_id='orbit-subsidiary-library' AND storage.allow_only_operation('storage.object.get_authenticated') AND orbit_tenant_internal.document_object_allowed(name,false));
CREATE POLICY orbit_scoped_doc_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK(bucket_id='orbit-subsidiary-library' AND storage.allow_only_operation('storage.object.upload') AND orbit_tenant_internal.document_object_allowed(name,true));
CREATE POLICY orbit_scoped_doc_read_guard ON storage.objects AS RESTRICTIVE FOR SELECT TO authenticated USING(bucket_id<>'orbit-subsidiary-library' OR (storage.allow_only_operation('storage.object.get_authenticated') AND orbit_tenant_internal.document_object_allowed(name,false)));
CREATE POLICY orbit_scoped_doc_insert_guard ON storage.objects AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK(bucket_id<>'orbit-subsidiary-library' OR (storage.allow_only_operation('storage.object.upload') AND orbit_tenant_internal.document_object_allowed(name,true)));
CREATE POLICY orbit_scoped_doc_no_update ON storage.objects AS RESTRICTIVE FOR UPDATE TO authenticated USING(bucket_id<>'orbit-subsidiary-library') WITH CHECK(bucket_id<>'orbit-subsidiary-library');
CREATE POLICY orbit_scoped_doc_no_delete ON storage.objects AS RESTRICTIVE FOR DELETE TO authenticated USING(bucket_id<>'orbit-subsidiary-library');
CREATE POLICY orbit_scoped_doc_no_anon ON storage.objects AS RESTRICTIVE FOR ALL TO anon USING(bucket_id<>'orbit-subsidiary-library') WITH CHECK(bucket_id<>'orbit-subsidiary-library');

CREATE FUNCTION orbit_tenant_internal.document_command(p_subsidiary uuid,p_revision bigint,p_action text,p_document uuid,p_upload uuid,p_title text,p_filename text,p_size bigint,p_notes text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; w record; d jsonb; pos bigint; mid text; u orbit_tenant_internal.document_uploads%ROWTYPE; existing_count int; vid uuid; did uuid; path text; v jsonb; n bigint;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_action='prepare' THEN
  IF p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
  IF p_upload IS NOT NULL OR p_filename IS NULL OR length(p_filename) NOT BETWEEN 1 AND 250 OR p_filename~'[[:cntrl:]/]' OR position(chr(92) in p_filename)>0 OR p_size IS NULL OR p_size NOT BETWEEN 1 AND 26214400 OR p_notes IS NULL OR length(p_notes)>4000 THEN RAISE EXCEPTION 'Invalid file metadata' USING ERRCODE='22023';END IF;
  IF p_document IS NULL THEN
   IF p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 250 THEN RAISE EXCEPTION 'Invalid document title' USING ERRCODE='22023';END IF;
   did:=gen_random_uuid();existing_count:=0;
  ELSE
   did:=p_document;
   SELECT x INTO d FROM jsonb_array_elements(coalesce(w.payload->'privateDocuments','[]')) x WHERE x->>'id'=did::text;
   IF d IS NULL OR (actor.persona='member' AND d->>'createdBy' IS DISTINCT FROM mid) THEN RAISE EXCEPTION 'ORBIT_DOCUMENT_WRITE_DENIED' USING ERRCODE='42501';END IF;
   existing_count:=jsonb_array_length(coalesce(d->'versions','[]'));
  END IF;
  IF EXISTS(SELECT 1 FROM orbit_tenant_internal.document_uploads t WHERE t.subsidiary_id=p_subsidiary AND t.document_id=did AND t.finalized_at IS NULL AND t.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'Document upload already in progress' USING ERRCODE='55000';END IF;
  -- Limit outstanding upload reservations per user; failed uploads expire.
  IF (SELECT count(*) FROM orbit_tenant_internal.document_uploads t WHERE t.subsidiary_id=p_subsidiary AND t.uploader=auth.uid() AND t.finalized_at IS NULL AND t.expires_at>clock_timestamp())>=5 THEN RAISE EXCEPTION 'Too many pending uploads' USING ERRCODE='55000';END IF;
  vid:=gen_random_uuid();path:=p_subsidiary::text||'/'||did::text||'/'||vid::text;
  INSERT INTO orbit_tenant_internal.document_uploads(id,subsidiary_id,document_id,uploader,slot,object_path,title,filename,size_bytes,notes,version_no,expires_at)
  VALUES(vid,p_subsidiary,did,auth.uid(),actor.member_slot,path,coalesce(d->>'title',btrim(p_title)),p_filename,p_size,p_notes,existing_count+1,clock_timestamp()+interval '15 minutes');
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',did,'upload_id',vid,'object_path',path,'version_no',existing_count+1);
 ELSIF p_action='finalize' THEN
  SELECT * INTO u FROM orbit_tenant_internal.document_uploads t WHERE t.id=p_upload AND t.subsidiary_id=p_subsidiary AND t.uploader=auth.uid() AND t.slot=actor.member_slot FOR UPDATE;
  IF NOT FOUND OR p_document IS DISTINCT FROM u.document_id THEN RAISE EXCEPTION 'ORBIT_UPLOAD_DENIED' USING ERRCODE='42501';END IF;
  IF u.finalized_at IS NOT NULL THEN RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',u.document_id,'revision',w.revision);END IF;
  IF u.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'Upload expired' USING ERRCODE='42501';END IF;
  SELECT x.item,x.ord INTO d,pos FROM jsonb_array_elements(coalesce(w.payload->'privateDocuments','[]')) WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=u.document_id::text;
  IF u.version_no<>coalesce(jsonb_array_length(d->'versions'),0)+1 OR (d IS NOT NULL AND actor.persona='member' AND d->>'createdBy' IS DISTINCT FROM mid) THEN RAISE EXCEPTION 'ORBIT_DOCUMENT_VERSION_CONFLICT' USING ERRCODE='40001';END IF;
  -- Storage service, not client metadata, must confirm the object exists with the reserved size and uploader.
  IF NOT EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='orbit-subsidiary-library' AND o.name=u.object_path AND o.owner_id=auth.uid()::text AND o.metadata->>'size'=u.size_bytes::text) THEN RAISE EXCEPTION 'Uploaded file not verified' USING ERRCODE='22023';END IF;
  v:=jsonb_build_object('id',u.id,'version',u.version_no,'filename',u.filename,'size',u.size_bytes,'notes',u.notes,'objectPath',u.object_path,'by',mid,'at',clock_timestamp());
  IF d IS NULL THEN
   d:=jsonb_build_object('id',u.document_id,'title',u.title,'createdBy',mid,'createdAt',clock_timestamp(),'versions',jsonb_build_array(v));
   w.payload:=jsonb_set(w.payload,'{privateDocuments}',coalesce(w.payload->'privateDocuments','[]')||jsonb_build_array(d));
  ELSE
   d:=d||jsonb_build_object('versions',(d->'versions')||jsonb_build_array(v),'updatedAt',clock_timestamp());
   w.payload:=jsonb_set(w.payload,ARRAY['privateDocuments',(pos-1)::text],d,false);
  END IF;
  UPDATE orbit_tenant_internal.workspace_snapshots SET payload=w.payload,revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO n;
  UPDATE orbit_tenant_internal.document_uploads SET finalized_at=clock_timestamp() WHERE id=u.id;
  INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'document_version_added',jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',u.document_id,'version',u.version_no,'revision',n));
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',u.document_id,'revision',n);
 ELSE RAISE EXCEPTION 'Invalid document command' USING ERRCODE='22023';END IF;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.document_command(uuid,bigint,text,uuid,uuid,text,text,bigint,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.document_command(uuid,bigint,text,uuid,uuid,text,text,bigint,text) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_document_v1(p_subsidiary uuid,p_revision bigint,p_action text,p_document uuid,p_upload uuid,p_title text,p_filename text,p_size bigint,p_notes text) RETURNS jsonb
LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.document_command(p_subsidiary,p_revision,p_action,p_document,p_upload,p_title,p_filename,p_size,p_notes)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_document_v1(uuid,bigint,text,uuid,uuid,text,text,bigint,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_document_v1(uuid,bigint,text,uuid,uuid,text,text,bigint,text) TO authenticated;
