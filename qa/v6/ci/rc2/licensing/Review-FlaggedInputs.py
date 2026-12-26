#!/usr/bin/env python3
"""Targeted RC2 evidence review, no build, no executable or dataset upload.
Re-use the exact verified source lock, and never execute package recipes.
"""
import collections
import contextlib
import hashlib
import importlib.util
import os
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from urllib.parse import unquote, urlsplit

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("source_inputs", HERE / "Verify-SourceInputs.py")
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)

PIN = "47141a2b82b5c774e961e3b4f5dcf3db8ef933f2"
GIT_BASES = {
    "mingw-w64-crt", "mingw-w64-headers", "mingw-w64-winpthreads",
    "mingw-w64-qt5-base", "mingw-w64-qt5-websockets",
}
DOCUMENTS = {
    "mingw-w64-portaudio": ("pa_stable_v190700_20210406.tgz", "portaudio/bindings/cpp/AUTHORS"),
    "mingw-w64-sqlite": ("sqlite-doc-3550000.zip", "sqlite-doc-3550000/copyright-release.pdf"),
}
DATA = {
    "bin/ALLCALL7.TXT": "ALLCALL7.TXT",
    "share/wsjtx/cty.dat": "cty.dat",
    "share/wsjtx/cty.dat_copyright.txt": "cty.dat_copyright.txt",
    "share/wsjtx/eclipse.txt": "eclipse.txt",
    "share/wsjtx/JPLEPH": "contrib/Ephemeris/JPLEPH",
    "share/wsjtx/USState.db": "USState.db",
}
NSIS = "mingw-w64-nsis"

def require(ok, msg):
    if not ok: raise RuntimeError(msg)

@contextlib.contextmanager
def archived_recipe(r):
    with tempfile.TemporaryDirectory(prefix="rc2-targeted-review-") as t:
        tmp = Path(t)
        fn = unquote(urlsplit(r["SourceOnlyURL"]).path.rsplit("/", 1)[-1])
        require(v.SAFE_COMPONENT.fullmatch(fn), "Unsafe archive filename")
        archive = tmp / fn
        v.fetch(r["SourceOnlyURL"], r["SourceOnlySHA256"], archive)
        root, count = v.extract_source_outer(archive, tmp / "outer", r["PackageBase"])
        require(v.digest(root / "PKGBUILD") == r["IncludedRecipeSHA256"], "Wrong PKGBUILD")
        g = v.parse_srcinfo(root / ".SRCINFO")
        require(v.single(g, "pkgbase") == r["PackageBase"] and v.src_version(g) == r["Version"], "Wrong source identity")
        yield root, v.declared_inputs(g)

def locked_file(root, specs, name):
    matches = [(p, sums) for _, s, sums in specs for p, _, git in [v.source_local(s)] if str(p) == name and not git]
    require(len(matches) == 1, "Missing or ambiguous regular input: " + name)
    p, sums = matches[0]
    f = root.joinpath(*p.parts)
    require(f.is_file(), "Missing archive member")
    strong = False
    for alg, expected in sums.items():
        if expected == "SKIP": continue
        require(v.digest(f, alg) == expected.lower(), "Declared checksum mismatch: " + name)
        strong |= alg in v.STRONG
    require(strong, "Strong checksum absent: " + name)
    return f

def sanitize_git(repo):
    require((repo / "objects").is_dir() and (repo / "HEAD").is_file(), "Missing bare repository")
    require(not (repo/"objects/info/alternates").exists() and not (repo/"objects/info/http-alternates").exists(), "External objects not permitted")
    (repo/"config").write_text("[core]\n\trepositoryformatversion = 0\n\tbare = true\n", encoding="utf-8")
    (repo/"config.worktree").unlink(missing_ok=True)
    # info/attributes overrides committed .gitattributes: do not silently remove a nonempty override.
    attr = repo/"info/attributes"
    require(not attr.exists() or not attr.read_bytes().strip(), "Unexpected uncommitted Git attributes")
    require(not (repo/"shallow").exists(), "Unexpected shallow source repository")

def git(repo, args, binary=False, timeout=180):
    return v.run(["git", "--git-dir="+str(repo), "-c", "core.hooksPath=/dev/null", *args], timeout=timeout, binary=binary, env=v.GIT_ENV)

def archive_hash(repo, commit, alg, temp):
    # MSYS2 pacman's calc_checksum_git(): git -c core.abbrev=no -C "$dir"
    # archive --format tar "$fragval" | "${integ}sum"
    # Stage the tar on disk to bound memory and detect git failure before hashing.
    tar = temp / "source-checksum.tar"
    try:
        with tar.open("xb") as f:
            subprocess.run(["git","--git-dir="+str(repo),"-c","core.hooksPath=/dev/null",
                            "-c","core.abbrev=no","archive","--format","tar",commit],
                           stdout=f, stderr=subprocess.PIPE, check=True, timeout=900, env=v.GIT_ENV)
        return v.digest(tar, alg)
    finally:
        tar.unlink(missing_ok=True)

def match_state(expected, actual):
    return "MATCH" if actual.lower() == expected.lower() else "MISMATCH"

def vcs_check(r, root, specs, previous, out):
    git_inputs = [(s, sums, p, url) for _,s,sums in specs for p,url,is_git in [v.source_local(s)] if is_git]
    require(len(git_inputs) == 1, "Expected exactly one declared Git input")
    s, sums, p, url = git_inputs[0]
    m = re.fullmatch(r"commit=([0-9a-f]{40})", urlsplit(url).fragment)
    require(m, "Expected full immutable commit selector")
    commit = m.group(1)
    repo = root.joinpath(*p.parts)
    sanitize_git(repo)
    require(git(repo, ["rev-parse","--verify",commit+"^{commit}"]).strip()==commit, "Wrong commit")
    tree = git(repo, ["rev-parse",commit+"^{tree}"]).strip()
    require(previous["Declaration"] == s and previous["GitCommit"] == commit and previous["GitTree"] == tree, "Pin/tree differs from successful collection")
    git(repo, ["fsck","--connectivity-only","--no-reflogs","--no-dangling"],timeout=900)
    require(previous["DeclaredChecksums"] == ";".join(f"{k}={val}" for k,val in sums.items()), "Declared checksum differs from earlier collection")
    required = {alg: val for alg,val in sums.items() if val != "SKIP"}
    require(required and any(a in v.STRONG for a in required), "No strong declared VCS checksum")
    rows=[]
    for alg, expected in required.items():
        actual=archive_hash(repo, commit, alg, root)
        rows.append(dict(Component=r["PackageBase"],Commit=commit,Tree=tree,Algorithm=alg,Expected=expected,Actual=actual,
                         Status=match_state(expected,actual)))
    return rows

def notice_bytes(archive, member):
    p = v.safe_rel(member)
    if archive.suffix.lower() == ".zip":
        with zipfile.ZipFile(archive) as z:
            matches=[i for i in z.infolist() if i.filename==str(p) and not i.is_dir()]
            require(len(matches)==1 and matches[0].file_size<=v.MAX_NOTICE,"Missing/oversize exact notice member")
            return z.read(matches[0])
    found=[]
    with v.tar_stream(archive) as t:
        for m in t:
            if m.name.removeprefix("./")==str(p):
                require(m.isfile() and m.size<=v.MAX_NOTICE,"Nonregular/oversize exact notice")
                found.append(t.extractfile(m).read())
    require(len(found)==1,"Missing/duplicate exact notice")
    return found[0]

def document_check(r, root, specs, out):
    outer, member = DOCUMENTS[r["PackageBase"]]
    archive = locked_file(root,specs,outer)
    data = notice_bytes(archive,member)
    target = out / ("portaudio-cpp-AUTHORS" if r["PackageBase"].endswith("portaudio") else "sqlite-copyright-release.pdf")
    target.write_bytes(data)
    if r["PackageBase"].endswith("portaudio"):
        if not data:
            status="EMPTY_AUTHORS_CONFIRMED"
            detail="Exact file has zero bytes; not lost attribution text. Other source notices remain applicable."
        elif v.textlike(data):
            status="TEXT_PRESERVED";detail="Exact author notice retained."
        else:
            status="NONEMPTY_BINARY_REVIEW";detail="Preserved bytes; manual format review needed."
    else:
        require(data.startswith(b"%PDF-"),"Expected PDF magic")
        txt=out/"sqlite-copyright-release-extract.txt"
        v.run(["pdftotext","-layout",str(target),str(txt)],timeout=60)
        s=txt.read_text(encoding="utf-8",errors="replace")
        require("Copyright Release" in s and "public domain" in s.lower(),"Unexpected PDF content; inspect exact notice")
        status="PDF_PRESERVED_AND_TEXT_EXTRACTED"
        detail="Contributor release template retained; not a signed affidavit or new legal approval."
    return dict(Component=r["PackageBase"],Archive=outer,Member=member,Bytes=len(data),SHA256=hashlib.sha256(data).hexdigest(),Status=status,Detail=detail)

def nsis_check(r, root, specs, graphics, out):
    f=locked_file(root,specs,"nsis-3.13-src.tar.bz2")
    rows=[]; snippets=[]
    with v.tar_stream(f) as t:
        for m in t:
            if not m.isfile(): continue
            p=v.safe_rel(m.name)
            if p.suffix.lower()==".bmp" and m.size<=v.MAX_NOTICE:
                h=hashlib.sha256(t.extractfile(m).read()).hexdigest()
                for k,x in graphics.items():
                    if x==h: rows.append(dict(PayloadPath=k,SHA256=x,Origin="NSIS pinned source archive",Member=str(p),Status="EXACT_MATCH"))
            elif p.suffix.lower() in (".nsh",".nsi") and m.size<=v.MAX_NOTICE and ("modern ui" in str(p).lower() or "mui" in str(p).lower()):
                s=t.extractfile(m).read().decode("utf-8","replace")
                for n,l in enumerate(s.splitlines(),1):
                    if re.search(r"modern-header\.bmp|MUI_HEADERIMAGE_BITMAP|modern-wizard\.bmp|MUI_WELCOMEFINISHPAGE_BITMAP",l,re.I):
                        snippets.append(f"{p}:{n}: {l}")
    (out/"nsis-source-graphic-references.txt").write_text("\n".join(snippets)+"\n",encoding="utf-8")
    return rows

def app_origin(out, graphics, data_rows):
    repo=Path(os.environ["GITHUB_WORKSPACE"])/".git"
    require(git(repo,["rev-parse","--verify",PIN+"^{commit}"]).strip()==PIN,"Pinned application absent")
    listing=git(repo,["ls-tree","-r","-z","--full-tree",PIN],binary=True)
    rows=[]; data=[]
    for entry in listing.split(b"\0"):
        if not entry:continue
        meta,path=entry.split(b"\t",1);mode,typ,oid=meta.decode().split()
        if typ!="blob":continue
        p=path.decode("utf-8","surrogateescape")
        if p.lower().endswith(".bmp"):
            blob=git(repo,["cat-file","blob",oid],binary=True)
            h=hashlib.sha256(blob).hexdigest()
            for k,x in graphics.items():
                if h==x:rows.append(dict(PayloadPath=k,SHA256=x,Origin="Pinned application Git tree",Member=p,Status="EXACT_MATCH"))
    for install, path in DATA.items():
        blob=git(repo,["show",PIN+":"+path],binary=True)
        h=hashlib.sha256(blob).hexdigest()
        expected=data_rows[install]
        data.append(dict(PayloadPath=install,SourcePath=path,Commit=PIN,ExpectedSHA256=expected,ActualSHA256=h,
                         Status="INHERITED_BYTES_MATCH_RIGHTS_OPEN" if h==expected else "SOURCE_BYTES_DIFFER_RIGHTS_OPEN",
                         LastSourceCommit=git(repo,["log","-1","--format=%H %cs %s",PIN,"--",path]).strip()[:600]))
    # No radio database bytes leave this job.
    return rows,data

def run_checks(out):
    lock=v.read_tsv(v.LOCK);pkgs=v.read_tsv(HERE/"packages.tsv");groups=v.validate(lock,pkgs)
    bybase={b:rs[0] for (b,_),rs in groups.items()}
    prev={r["PackageBase"]:r for r in v.read_tsv(HERE/"vcs-review-lock.tsv")}
    require(set(prev)==GIT_BASES,"Unexpected VCS review lock")
    inventory=v.read_tsv(HERE/"payload-license-matrix.tsv")
    graphics={r["PayloadPath"]:r["SHA256"] for r in inventory if r["EvidenceStatus"]=="ORIGIN_TO_VERIFY"}
    data={r["PayloadPath"]:r["SHA256"] for r in inventory if r["PayloadPath"] in DATA}
    require(len(graphics)==2 and set(data)==set(DATA),"Wrong payload manifest")
    results=[];docs=[];images=[];errors=[]
    for base in sorted(GIT_BASES|set(DOCUMENTS)|{NSIS}):
        try:
            with archived_recipe(bybase[base]) as (root,declared):
                if base in GIT_BASES:results.extend(vcs_check(bybase[base],root,declared,prev[base],out))
                elif base in DOCUMENTS:docs.append(document_check(bybase[base],root,declared,out))
                else:images.extend(nsis_check(bybase[base],root,declared,graphics,out))
            print(base,"review collected",flush=True)
        except Exception as e:
            errors.append(dict(Component=base,Issue=v.clean(e)));print(base,v.clean(e),flush=True)
    datasets=[]
    try:
        app_images,datasets=app_origin(out,graphics,data);images.extend(app_images)
    except Exception as e:errors.append(dict(Component="application",Issue=v.clean(e)))
    for p,h in graphics.items():
        if not any(r["PayloadPath"]==p for r in images):
            images.append(dict(PayloadPath=p,SHA256=h,Origin="",Member="",Status="NO_MATCH_IN_TARGETED_SOURCES"))
    v.write_tsv(out/"vcs-checksums.tsv",results,["Component","Commit","Tree","Algorithm","Expected","Actual","Status"])
    v.write_tsv(out/"notice-format-review.tsv",docs,["Component","Archive","Member","Bytes","SHA256","Status","Detail"])
    v.write_tsv(out/"nsis-graphic-review.tsv",images,["PayloadPath","SHA256","Origin","Member","Status"])
    v.write_tsv(out/"dataset-origin-review.tsv",datasets,["PayloadPath","SourcePath","Commit","ExpectedSHA256","ActualSHA256","Status","LastSourceCommit"])
    v.write_tsv(out/"collection-errors.tsv",errors,["Component","Issue"])
    passed={r["Component"] for r in results if r["Status"]=="MATCH"} - {r["Component"] for r in results if r["Status"]!="MATCH"}
    text=f"Git declared checksum matches: {len(passed)}/5\nNotice format reviews collected: {len(docs)}/2\nApplication dataset origin rows: {len(datasets)}/6 (rights still OPEN)\nNSIS graphic exact matches in targeted sources: {len({r['PayloadPath'] for r in images if r['Status']=='EXACT_MATCH'})}/2\nCollection errors: {len(errors)}\nRELEASE HOLD: source/relink, component terms, dataset rights and final candidate QA remain open.\n"
    (out/"RESULT.txt").write_text(text,encoding="utf-8");print(text)
    require(passed==GIT_BASES and len(docs)==2 and len(datasets)==6 and not errors, "Targeted evidence verification incomplete")

def selftest():
    v.test_packed_git_archive()
    with tempfile.TemporaryDirectory() as t:
        tmp=Path(t);repo=tmp/"fixture";repo.mkdir()
        v.run(["git","init","-q",str(repo)],env=v.GIT_ENV)
        (repo/"empty").touch();(repo/"README").write_text("Synthetic VCS checksum fixture\n")
        v.run(["git","-C",str(repo),"add","."],env=v.GIT_ENV)
        v.run(["git","-C",str(repo),"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","fixture"],env=v.GIT_ENV)
        pin=v.run(["git","-C",str(repo),"rev-parse","HEAD"],env=v.GIT_ENV).strip()
        expect=hashlib.sha256(v.run(["git","-c","core.abbrev=no","-C",str(repo),"archive","--format","tar",pin],binary=True,env=v.GIT_ENV)).hexdigest()
        actual=archive_hash(repo/".git",pin,"sha256",tmp)
        require(match_state(expect,actual)=="MATCH" and match_state("0"*64,actual)=="MISMATCH","Git checksum match and negative fixture failed")
        require(not (tmp/"source-checksum.tar").exists(),"Fixture tar was not cleaned")
        print("PASS: deterministic Git archive checksum matches makepkg command; mismatch not accepted; temp tar removed")

if __name__=="__main__":
    require(len(sys.argv)==2,"Usage: Review-FlaggedInputs.py OUTPUT | --validate-only")
    if sys.argv[1]=="--validate-only":selftest()
    else:
        require((os.environ.get("GITHUB_ACTIONS"),os.environ.get("GITHUB_REPOSITORY"),os.environ.get("GITHUB_REF"))==("true","jamesskala/wsjt-z","refs/heads/compliance/rc2-source-review"),"Isolated review branch only")
        out=Path(sys.argv[1]);out.mkdir(parents=True,exist_ok=True)
        require(not any(out.iterdir()),"Output must be empty")
        run_checks(out)
