#!/usr/bin/env python3
"""Collect exact RC2 dependency source inputs and license evidence, not a build.
Only text evidence/notice candidates leave the hosted runner. Never run PKGBUILD.
"""
from __future__ import annotations
import collections, contextlib, csv, hashlib, os, re, shutil, subprocess, sys, tarfile, tempfile, zipfile
from pathlib import Path, PurePosixPath
from urllib.parse import urlsplit, unquote, quote

HERE = Path(__file__).resolve().parent
LOCK = HERE / "verified-source-lock.tsv"
ORIGIN = "https://mirror.msys2.org/mingw/"
FALLBACK = "https://repo.msys2.org/mingw/"
HEX = re.compile(r"^[a-f0-9]{64}$")
SAFE_COMPONENT = re.compile(r"^[A-Za-z0-9_.+~:-]+$")
ARCHIVE_EXT = (".tar.gz", ".tar.xz", ".tar.bz2", ".tar.lz", ".tar.zst", ".tgz", ".tbz2", ".zip")
MAX_NOTICE = 2 * 1024 * 1024
MAX_ARCHIVE = 2_000_000_000
ALGS = {"sha256sums":"sha256", "sha512sums":"sha512", "b2sums":"blake2b",
        "sha384sums":"sha384", "sha224sums":"sha224", "sha1sums":"sha1", "md5sums":"md5"}
STRONG = {"sha256", "sha512", "blake2b", "sha384", "sha224"}
GIT_ENV = dict(os.environ, GIT_CONFIG_SYSTEM="/dev/null", GIT_CONFIG_GLOBAL="/dev/null",
               GIT_NO_REPLACE_OBJECTS="1", GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")

def read_tsv(path):
    with path.open(encoding="utf-8", newline="") as f: return list(csv.DictReader(f,delimiter="\t"))
def write_tsv(path, rows, cols):
    with path.open("w", encoding="utf-8", newline="") as f:
        w=csv.DictWriter(f,fieldnames=cols,delimiter="\t",lineterminator="\n");w.writeheader();w.writerows(rows)
def digest(path, alg="sha256"):
    h=hashlib.new(alg)
    with path.open("rb") as f:
        for chunk in iter(lambda:f.read(1024*1024),b""): h.update(chunk)
    return h.hexdigest()
def run(args, timeout=120, binary=False, env=None):
    p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout,env=env)
    if p.returncode: raise RuntimeError(f"{args[0]} exited {p.returncode}: {p.stderr.decode('utf-8','replace')[-350:]}")
    return p.stdout if binary else p.stdout.decode("utf-8","replace")
def safe_rel(raw):
    raw=raw.removeprefix("./")
    p=PurePosixPath(raw)
    if not raw or p.is_absolute() or ".." in p.parts or "\\" in raw or any(ord(c)<32 for c in raw):
        raise ValueError(f"Unsafe archive name: {raw!r}")
    return p
def clean(s): return str(s).replace("\r"," ").replace("\n"," ").replace("\t"," ")[:800]
def fetch(url, expected, target):
    if not HEX.fullmatch(expected): raise ValueError("Unverified download digest")
    if not url.startswith(ORIGIN): raise ValueError("Unapproved package mirror")
    suffix=url[len(ORIGIN):]
    if "/" not in suffix or "?" in suffix or "#" in suffix or ".." in suffix.split("/"):
        raise ValueError("Unsafe locked source URL")
    for base in (ORIGIN,FALLBACK):
        tmp=target.with_suffix(target.suffix+".part")
        p=subprocess.run(["curl","--fail","--silent","--show-error","--location",
                         "--proto","=https","--proto-redir","=https","--retry","2",
                         "--connect-timeout","20","--max-time","600",
                         "--max-filesize",str(MAX_ARCHIVE),"-o",str(tmp),base+suffix],capture_output=True,timeout=1850)
        if p.returncode==0 and tmp.is_file() and digest(tmp)==expected:
            tmp.replace(target);return
        tmp.unlink(missing_ok=True)
    raise RuntimeError("Exact SHA256-locked archive not recoverable: "+suffix)

@contextlib.contextmanager
def tar_stream(path):
    name=path.name.lower();proc=None
    try:
        if name.endswith((".tar.zst",".src.tar.zst",".pkg.tar.zst")):
            proc=subprocess.Popen(["zstd","-q","-d","-c","--",str(path)],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
        elif name.endswith(".tar.lz"):
            proc=subprocess.Popen(["lzip","-d","-c","--",str(path)],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
        if proc:
            with tarfile.open(fileobj=proc.stdout,mode="r|") as t: yield t
            while proc.stdout.read(1024*1024): pass
            if proc.wait(timeout=60): raise RuntimeError(f"Decompression failed: {path.name}")
        else:
            with tarfile.open(path,mode="r|*") as t: yield t
    finally:
        if proc:
            if proc.stdout: proc.stdout.close()
            if proc.poll() is None: proc.terminate();proc.wait(timeout=30)

def extract_source_outer(archive, dest, base):
    # No path traversal, links, device nodes, or external scripts.
    count=total=0;seen=set()
    with tar_stream(archive) as t:
        for m in t:
            p=safe_rel(m.name)
            if not p.parts or p.parts[0]!=base: raise RuntimeError("Unanticipated source archive root")
            # Empty refs/ and objects/info/ directories are required by Git
            # even when the source archive stores all refs in packed-refs.
            if m.isdir():
                dest.joinpath(*p.parts).mkdir(parents=True,exist_ok=True)
                continue
            if not m.isfile(): raise RuntimeError(f"Source archive contains unsupported nonregular member: {p}")
            if str(p) in seen: raise RuntimeError("Duplicate archive member: "+str(p))
            seen.add(str(p));count+=1;total+=m.size
            if total>MAX_ARCHIVE*3: raise RuntimeError("Expanded source archive exceeds size limit")
            f=dest.joinpath(*p.parts);f.parent.mkdir(parents=True,exist_ok=True)
            inp=t.extractfile(m)
            if inp is None: raise RuntimeError("Missing regular file")
            with f.open("xb") as out: shutil.copyfileobj(inp,out,1024*1024)
    if count==0: raise RuntimeError("Empty source archive")
    return dest/base,count

def parse_srcinfo(path):
    groups=collections.defaultdict(list)
    for line in path.read_text(encoding="utf-8").splitlines():
        line=line.strip()
        if not line or line.startswith("#") or " = " not in line: continue
        k,v=line.split(" = ",1);groups[k].append(v)
    return groups
def single(g,k):
    a=g.get(k,[])
    if len(a)!=1: raise ValueError("Missing/ambiguous .SRCINFO field "+k)
    return a[0]
def src_version(g):
    e=g.get("epoch",[])
    return (e[0]+"~" if e and e[0]!="0" else "")+single(g,"pkgver")+"-"+single(g,"pkgrel")
def declared_inputs(g):
    out=[]
    for key,specs in g.items():
        if not (key=="source" or key.startswith("source_")):continue
        suffix=key[len("source"):]
        sums={}
        for k,alg in ALGS.items():
            values=g.get(k+suffix,[])
            if values:
                if len(values)!=len(specs):raise ValueError("Source/checksum count mismatch: "+k+suffix)
                sums[alg]=values
        for i,s in enumerate(specs):
            out.append((key,s,{a:vs[i] for a,vs in sums.items()}))
    if not out:raise ValueError("No declared sources")
    return out
def source_local(spec):
    alias,sep,url=spec.partition("::")
    if not sep:url=alias;alias=""
    u=urlsplit(url)
    is_git=u.scheme in ("git","git+https","git+http","git+ssh") or url.startswith("git+")
    if alias: name=alias
    elif u.scheme:
        name=unquote(PurePosixPath(u.path).name)
        if is_git and name.endswith(".git"):name=name[:-4]
    else:name=url
    return safe_rel(name),url,is_git

def textlike(data):
    if not data:return False
    if data.startswith((b"\xff\xfe",b"\xfe\xff")):
        try:data.decode("utf-16");return True
        except UnicodeError:return False
    return b"\x00" not in data
def notice_name(p):
    name=p.name.lower()
    return (bool(re.match(r"^(?:licen[cs]e|copying|copyright|notice)(?:$|[._ -]|[0-9])",name))
            or name in {"authors","authors.txt","thanks","ftl.txt","qt_attribution.json","qt_attributions.json"})
def source_notice(p):
    parts=[s.lower() for s in p.parts]
    relevant=notice_name(p) or any(s in ("licenses","licences") for s in parts[:-1])
    return relevant and (len(parts)<=4 or any(s in ("3rdparty","thirdparty","third-party","licenses","licences") for s in parts)
                         or p.name.lower().startswith("qt_attribution"))
def binary_notice(p):
    s=str(p).lower()
    return s.startswith("ucrt64/share/") and ("/share/licenses/" in s or notice_name(p))
class Audit:
    def __init__(self,out):
        self.out=out;self.n=out/"THIRD-PARTY-NOTICES-CANDIDATE";self.n.mkdir()
        self.inputrows=[];self.packagerows=[];self.baserows=[];self.notices=[];self.issues=[];self.graphics=[];self.embedded=[]
    def issue(self,where,why): self.issues.append(dict(Component=where,Issue=clean(why)))
    def add_notice(self,group,origin,p,data):
        if len(data)>MAX_NOTICE or not textlike(data):
            self.issue(group,"Notice candidate nontext/oversize: "+str(p));return
        target=self.n.joinpath(*safe_rel(group).parts,*safe_rel(str(p)).parts)
        target.parent.mkdir(parents=True,exist_ok=True)
        if target.exists():
            if target.read_bytes()==data:return
            self.issue(group,"Conflicting notice bytes at "+str(p));return
        target.write_bytes(data)
        self.notices.append(dict(Component=group,Origin=origin,RelativePath=str(target.relative_to(self.n)),SHA256=hashlib.sha256(data).hexdigest(),Bytes=str(len(data))))
    def inventory_nested(self,base,archive):
        origin=archive.name
        prefix=f"source/{base}/{archive.name}"
        count=0
        if archive.name.lower().endswith(".zip"):
            with zipfile.ZipFile(archive) as z:
                for m in z.infolist():
                    if m.is_dir():continue
                    p=safe_rel(m.filename)
                    if source_notice(p):
                        if m.file_size>MAX_NOTICE:self.issue(base,"Oversized source notice: "+str(p));continue
                        self.add_notice(prefix,origin,p,z.read(m));count+=1
        else:
            with tar_stream(archive) as t:
                for m in t:
                    if not m.isfile():continue
                    p=safe_rel(m.name)
                    if source_notice(p):
                        if m.size>MAX_NOTICE:self.issue(base,"Oversized source notice: "+str(p));continue
                        self.add_notice(prefix,origin,p,t.extractfile(m).read());count+=1
        return count
    def git_cmd(self,repo,args,timeout=120,binary=False):
        return run(["git","--git-dir="+str(repo),"-c","core.hooksPath=/dev/null",*args],timeout,binary,env=GIT_ENV)
    def inspect_git(self,base,repo,url,version):
        if not (repo/"objects").is_dir() or not (repo/"HEAD").is_file():raise RuntimeError("Declared Git source missing bare repository")
        # Discard downloaded configuration, hooks and alternates; never check out or run source.
        if (repo/"objects/info/alternates").exists() or (repo/"objects/info/http-alternates").exists():
            raise RuntimeError("Archived Git repo refers to external object database")
        (repo/"config").write_text("[core]\n\trepositoryformatversion = 0\n\tbare = true\n",encoding="utf-8")
        (repo/"config.worktree").unlink(missing_ok=True)
        fragment=urlsplit(url).fragment
        parts=fragment.split("?",1)[0].split("=",1)
        kind,ref=(parts[0],unquote(parts[1])) if len(parts)==2 else ("HEAD","HEAD")
        if kind=="commit":
            if not re.fullmatch(r"[0-9a-fA-F]{7,64}",ref):raise RuntimeError("Invalid declared Git commit")
            obj=ref
        elif kind in ("tag","branch"):
            obj=("refs/tags/" if kind=="tag" else "refs/heads/")+ref
            run(["git","check-ref-format",obj],env=GIT_ENV)
        elif kind=="HEAD":obj="HEAD"
        else:raise RuntimeError("Unsupported VCS source selector: "+fragment)
        commit=self.git_cmd(repo,["rev-parse","--verify","--end-of-options",obj+"^{commit}"]).strip()
        if not re.fullmatch(r"[0-9a-f]{40,64}",commit):raise RuntimeError("Git ref does not resolve to commit")
        tree=self.git_cmd(repo,["rev-parse","--verify",commit+"^{tree}"]).strip()
        version_pin=re.search(r"\.g([0-9a-f]{7,40})-",version)
        if version_pin and not commit.startswith(version_pin.group(1)):raise RuntimeError("Archived Git commit does not match package version hash")
        self.git_cmd(repo,["fsck","--connectivity-only","--no-reflogs","--no-dangling"],timeout=900)
        listing=self.git_cmd(repo,["ls-tree","-r","-z","--full-tree",commit],timeout=180,binary=True)
        links=[];count=0
        for raw in listing.split(b"\x00"):
            if not raw:continue
            meta,path=raw.split(b"\t",1);mode,typ,oid=meta.decode().split()
            p=safe_rel(path.decode("utf-8","surrogateescape"))
            if mode=="160000":links.append((str(p),oid))
            elif typ=="blob" and source_notice(p):
                size=int(self.git_cmd(repo,["cat-file","-s",oid]).strip())
                if size>MAX_NOTICE:self.issue(base,"Oversize Git notice: "+str(p));continue
                data=self.git_cmd(repo,["cat-file","blob",oid],binary=True)
                self.add_notice(f"source-git/{base}/{repo.name}",f"{commit}:{p}",p,data);count+=1
        for path,oid in links:self.embedded.append(dict(Component=base,Repository=repo.name,Commit=commit,Path=path,GitlinkCommit=oid))
        if links:self.issue(base,"Gitlinks present; check declared inputs cover submodules: "+str(len(links)))
        status="VCS_PIN_RESOLVED" if kind in ("commit","tag") or version_pin else "VCS_ARCHIVED_REF_REVIEW"
        if status!="VCS_PIN_RESOLVED":self.issue(base,"Mutable archived VCS ref resolved; establish exact build revision")
        return status,commit,tree,count
    def source_group(self,rows,tmp):
        r=rows[0];base=r["PackageBase"];version=r["Version"];sha=r["SourceOnlySHA256"]
        result=dict(PackageBase=base,Version=version,ArchiveSHA256=sha,RecipeSHA256=r["IncludedRecipeSHA256"],DeclaredInputs="0",VerifiedInputs="0",EmbeddedGit="0",Status="OPEN",Detail="")
        seen={}
        try:
            filename=unquote(urlsplit(r["SourceOnlyURL"]).path.rsplit("/",1)[-1])
            if not SAFE_COMPONENT.fullmatch(filename):raise RuntimeError("Unexpected source archive name")
            file=tmp/filename;fetch(r["SourceOnlyURL"],sha,file)
            root,num=extract_source_outer(file,tmp/"outer",base)
            if digest(root/"PKGBUILD")!=r["IncludedRecipeSHA256"]:raise RuntimeError("PKGBUILD hash does not match verified signed binary .BUILDINFO")
            g=parse_srcinfo(root/".SRCINFO")
            if single(g,"pkgbase")!=base or src_version(g)!=version:raise RuntimeError(".SRCINFO pkgbase or version differs from lock")
            declared=declared_inputs(g)
            result["DeclaredInputs"]=str(len(declared))
            # Keep recipes in the verified archive; report only their hashes and declarations.
            for group,spec,sums in declared:
                item=dict(PackageBase=base,Version=version,Group=group,Declaration=spec,LocalMember="",SHA256="",DeclaredChecksums=";".join(f"{k}={v}" for k,v in sums.items()),GitCommit="",GitTree="",NoticeCandidates="0",Status="OPEN",Detail="")
                try:
                    p,url,is_git=source_local(spec);item["LocalMember"]=str(p);path=root.joinpath(*p.parts)
                    if is_git:
                        if (str(p),url) in seen:status,commit,tree,count=seen[(str(p),url)]
                        else:
                            status,commit,tree,count=self.inspect_git(base,path,url,version)
                            seen[(str(p),url)]=(status,commit,tree,count);result["EmbeddedGit"]=str(int(result["EmbeddedGit"])+1)
                        item.update(Status=status,GitCommit=commit,GitTree=tree,NoticeCandidates=str(count))
                        if any(v!="SKIP" for v in sums.values()):self.issue(base,"VCS checksum needs file-specific verification: "+spec)
                    else:
                        if not path.is_file():raise RuntimeError("Declared source member absent")
                        item["SHA256"]=digest(path)
                        checked=[];strong=False
                        for alg,expected in sums.items():
                            if expected=="SKIP":continue
                            if digest(path,alg).lower()!=expected.lower():raise RuntimeError(f"{alg} mismatch")
                            checked.append(alg);strong|=alg in STRONG
                        if strong:item["Status"]="CHECKSUM_VERIFIED"
                        elif checked:item["Status"]="WEAK_CHECKSUM_REVIEW";self.issue(base,"Only weak declared checksum: "+str(p))
                        elif path.name.lower().endswith((".sig",".asc",".sign")):
                            item["Status"]="SIGNATURE_SIDECAR_PRESENT";item["Detail"]="Outer archive SHA256 locked; upstream detached signature not independently verified."
                        else:item["Status"]="ARCHIVE_HASH_ONLY_REVIEW";self.issue(base,"No strong declared checksum: "+str(p))
                        if path.name.lower().endswith(ARCHIVE_EXT) and str(p) not in seen:
                            count=self.inventory_nested(base,path);item["NoticeCandidates"]=str(count);seen[str(p)]=count
                        elif notice_name(p):
                            if path.stat().st_size<=MAX_NOTICE:self.add_notice("source-recipe/"+base,str(p),p,path.read_bytes())
                    if item["Status"] in ("CHECKSUM_VERIFIED","VCS_PIN_RESOLVED","SIGNATURE_SIDECAR_PRESENT"):
                        result["VerifiedInputs"]=str(int(result["VerifiedInputs"])+1)
                except Exception as e:item["Status"]="OPEN";item["Detail"]=clean(e);self.issue(base,item["Detail"]+" ["+spec+"]")
                self.inputrows.append(item)
            if result["DeclaredInputs"]==result["VerifiedInputs"]:result["Status"]="DECLARED_INPUTS_VERIFIED"
            result["Detail"]=f"{num} outer source members; source/license completeness still requires human review."
        except Exception as e:result["Detail"]=clean(e);self.issue(base,result["Detail"])
        self.baserows.append(result)
        print(base,version,result["Status"],result["VerifiedInputs"]+"/"+result["DeclaredInputs"],result["Detail"],flush=True)
    def binary_package(self,r,package,tmp,graphics):
        name=r["Package"];version=r["Version"]
        res=dict(Package=name,Version=version,PackageSHA256=r["PackageSHA256"],NoticeFiles="0",Status="OPEN",Detail="")
        try:
            # Earlier signed archive and DLL checks anchor these precise bytes.
            fn=f"{name}-{version}-{package['Architecture']}.pkg.tar.zst"
            file=tmp/fn;fetch(ORIGIN+"ucrt64/"+quote(fn,safe="~+-._"),r["PackageSHA256"],file)
            found=0;gmatch={}
            with tar_stream(file) as t:
                for m in t:
                    if not m.isfile():continue
                    p=safe_rel(m.name);license_file=binary_notice(p)
                    bitmap=name.endswith("-nsis") and p.suffix.lower()==".bmp" and m.size<=MAX_NOTICE
                    if not (license_file or bitmap):continue
                    if m.size>MAX_NOTICE:self.issue(name,"Oversize binary package notice "+str(p));continue
                    data=t.extractfile(m).read()
                    if license_file:
                        before=len(self.notices);self.add_notice("binary-package/"+name,fn,p,data);found+=len(self.notices)-before
                    if bitmap:
                        h=hashlib.sha256(data).hexdigest()
                        for path,expected in graphics.items():
                            if h==expected:gmatch.setdefault(path,[]).append(str(p))
            if name.endswith("-nsis"):
                for path,expected in graphics.items():
                    matches=gmatch.get(path,[])
                    self.graphics.append(dict(PayloadPath=path,SHA256=expected,PackageMatches=";".join(matches),Status="EXACT_MATCH" if matches else "ORIGIN_OPEN"))
                    if not matches:self.issue(name,"NSIS bitmap origin open: "+path)
            res["NoticeFiles"]=str(found)
            res["Status"]="NOTICE_CANDIDATES_COLLECTED" if found else "NO_BINARY_NOTICE_FOUND"
            if not found:res["Detail"]="Consult verified source notices; absence in binary package is not proof of missing license."
        except Exception as e:res["Detail"]=clean(e);self.issue(name,res["Detail"])
        self.packagerows.append(res)
        print(name,res["Status"],res["NoticeFiles"],flush=True)
    def project_notices(self):
        """Retain project-specific original notices and exact upstream commit identities."""
        pins=[
            ("application","", "47141a2b82b5c774e961e3b4f5dcf3db8ef933f2",[
                "AUTHORS","COPYING","THANKS","doc/common/license.adoc","debian/copyright.in",
                "cty.dat_copyright.txt","contrib/QDarkStyleSheet/AUTHORS.md","contrib/QDarkStyleSheet/LICENSE.md",
                "map65/LICENSE_WHEATLEY.TXT","map65/resources/qthid/AUTHORS.qthid.4.1.txt",
                "map65/resources/qthid/AUTHORS.qthid4.0.txt","map65/resources/qthid/LICENSE.txt",
                "qmap/LICENSE_WHEATLEY.TXT","qmap/resources/qthid/AUTHORS.qthid.4.1.txt",
                "qmap/resources/qthid/AUTHORS.qthid4.0.txt","qmap/resources/qthid/LICENSE.txt"]),
            ("Hamlib","https://github.com/Hamlib/Hamlib.git","74c1043f0046edeb54ea41ea6bd8904c4a1daebf",
                ["AUTHORS","COPYING","COPYING.LIB","LICENSE"]),
            ("OmniRig","https://github.com/VE3NEA/OmniRig.git","da3720cef146e63f8f9ddcfcecf07d3d41c3f7b5",["LICENSE"])
        ]
        records=[]
        for group,url,sha,paths in pins:
            row=dict(Component=group,Commit=sha,Tree="",NoticeFiles="0",SpecialEvidence="",Status="OPEN",Detail="")
            try:
                with tempfile.TemporaryDirectory(prefix="rc2-pinned-notices-") as t:
                    if url:
                        repo=Path(t)/"source.git"
                        run(["git","init","--bare",str(repo)],env=GIT_ENV)
                        self.git_cmd(repo,["fetch","--depth=1","--no-tags",url,sha],timeout=600)
                        got=self.git_cmd(repo,["rev-parse","FETCH_HEAD"]).strip()
                        if got!=sha:raise RuntimeError("Fetched source does not match pinned commit")
                    else:repo=Path(os.environ["GITHUB_WORKSPACE"])/".git"
                    got=self.git_cmd(repo,["rev-parse","--verify",sha+"^{commit}"]).strip()
                    if got!=sha:raise RuntimeError("Local pinned commit not verified")
                    row["Tree"]=self.git_cmd(repo,["rev-parse",sha+"^{tree}"]).strip()
                    for path in paths:
                        data=self.git_cmd(repo,["show",sha+":"+path],binary=True)
                        self.add_notice("project/"+group,f"{sha}:{path}",safe_rel(path),data)
                        row["NoticeFiles"]=str(int(row["NoticeFiles"])+1)
                    if group=="OmniRig":
                        tlb=self.git_cmd(repo,["show",sha+":OmniRig.tlb"],binary=True)
                        ridl=self.git_cmd(repo,["show",sha+":OmniRig.ridl"],binary=True)
                        actual=hashlib.sha256(tlb).hexdigest()
                        if actual!="9b050dd111ea9b181a99be1732cbdb1a5572c752a8edfe5a73f704bd4af7e66e":raise RuntimeError("OmniRig type library differs from RC2")
                        row["SpecialEvidence"]="TLB SHA256 "+actual+"; RIDL SHA256 "+hashlib.sha256(ridl).hexdigest()
                    elif group=="application":
                        # Keep the original GPL header attribution without distributing source code here.
                        h=self.git_cmd(repo,["show",sha+":qcustomplot-source/qcustomplot.h"],binary=True)
                        header=b"\n".join(h.splitlines()[:24])+b"\n"
                        self.add_notice("project/application",f"{sha}:qcustomplot-source/qcustomplot.h header",safe_rel("qcustomplot-source/NOTICE-header.txt"),header)
                        row["SpecialEvidence"]="Pinned merge and notice evidence only; final modified build source archive still required."
                        self.issue(group,"cty.dat copyright notice incomplete; data origins, redistribution and final build-source archive still require review")
                    row["Status"]="PIN_AND_NOTICE_CANDIDATES_VERIFIED"
            except Exception as e:row["Detail"]=clean(e);self.issue(group,row["Detail"])
            records.append(row);print(group,row["Status"],row["Detail"],flush=True)
        write_tsv(self.out/"project-notice-results.tsv",records,["Component","Commit","Tree","NoticeFiles","SpecialEvidence","Status","Detail"])
        return all(r["Status"]=="PIN_AND_NOTICE_CANDIDATES_VERIFIED" for r in records)
    def write_results(self):
        tables=[("source-input-verification.tsv",self.inputrows,["PackageBase","Version","Group","Declaration","LocalMember","SHA256","DeclaredChecksums","GitCommit","GitTree","NoticeCandidates","Status","Detail"]),
                ("source-base-results.tsv",self.baserows,["PackageBase","Version","ArchiveSHA256","RecipeSHA256","DeclaredInputs","VerifiedInputs","EmbeddedGit","Status","Detail"]),
                ("package-notice-results.tsv",self.packagerows,["Package","Version","PackageSHA256","NoticeFiles","Status","Detail"]),
                ("notice-manifest.tsv",self.notices,["Component","Origin","RelativePath","SHA256","Bytes"]),
                ("open-review-items.tsv",self.issues,["Component","Issue"]),
                ("nsis-graphics-provenance.tsv",self.graphics,["PayloadPath","SHA256","PackageMatches","Status"]),
                ("embedded-gitlinks.tsv",self.embedded,["Component","Repository","Commit","Path","GitlinkCommit"])]
        for f,rows,cols in tables:write_tsv(self.out/f,rows,cols)
    def finish(self):
        self.write_results()
        (self.n/"README-REVIEW-ONLY.md").write_text("# Third-party notice candidates — review only\n\nThese files were collected byte-for-byte from the locked dependency packages, their declared sources, and pinned project sources. See the accompanying notice-manifest.tsv for origins and SHA256. They are not a complete attribution or license bundle and do not establish permission to publish an installer. Preserve original authors, copyright notices, license terms and source/relink requirements. No binary or full source archive is included. Review embedded third-party components, data rights and final build outputs separately.\n",encoding="utf-8")
        verified=sum(r["Status"]=="DECLARED_INPUTS_VERIFIED" for r in self.baserows)
        counts=collections.Counter(r["Status"] for r in self.inputrows)
        text=(f"Exact source bases with verified declared inputs: {verified}/{len(self.baserows)}\n"
              f"Declared input states: {dict(sorted(counts.items()))}\n"
              f"Binary package notices reviewed: {len(self.packagerows)}/38\n"
              f"Notice candidates preserved: {len(self.notices)}\n"
              f"Open review items: {len(self.issues)}\n"
              "RELEASE HOLD: this is source-input and notice evidence, not legal clearance, complete embedded-component review or permission to publish.\n")
        (self.out/"RESULT.txt").write_text(text,encoding="utf-8");print(text,flush=True)
        if verified!=32 or any(r["Status"]=="OPEN" for r in self.packagerows):raise SystemExit(1)

def validate(lock,packages):
    assert len(lock)==38 and len(packages)==38
    assert {r["Package"] for r in lock}=={r["Package"] for r in packages}
    assert len({r["SourceOnlySHA256"] for r in lock})==32
    groups=collections.defaultdict(list)
    for r in lock:
        assert r["Status"]=="PACKAGE_AND_RECIPE_VERIFIED"
        assert all(HEX.fullmatch(r[k]) for k in ("PackageSHA256","BuildInfoRecipeSHA256","SourceOnlySHA256","IncludedRecipeSHA256"))
        assert r["BuildInfoRecipeSHA256"]==r["IncludedRecipeSHA256"]
        assert r["SourceOnlyURL"].startswith(ORIGIN+"sources/")
        assert all(SAFE_COMPONENT.fullmatch(r[k]) for k in ("Package","PackageBase","Version"))
        groups[(r["PackageBase"],r["Version"])].append(r)
    assert len(groups)==32
    for rows in groups.values():
        for k in ("SourceOnlySHA256","IncludedRecipeSHA256","SourceOnlyURL"):
            assert len({r[k] for r in rows})==1
    return groups

def test_packed_git_archive():
    """Regression: archive a real packed bare repo with empty refs directories."""
    with tempfile.TemporaryDirectory(prefix="rc2-packed-ref-fixture-") as t:
        tmp=Path(t);work=tmp/"work";work.mkdir()
        run(["git","init","-q",str(work)],env=GIT_ENV)
        (work/"LICENSE").write_text("Synthetic notice for archive fixture.\n",encoding="utf-8")
        run(["git","-C",str(work),"add","LICENSE"],env=GIT_ENV)
        run(["git","-C",str(work),"-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","fixture"],env=GIT_ENV)
        pin=run(["git","-C",str(work),"rev-parse","HEAD"],env=GIT_ENV).strip()
        root=tmp/"fixture";root.mkdir();bare=root/"repo.git"
        # Local synthetic source only; do not clone downloaded source or run hooks.
        run(["git","clone","-q","--bare",str(work),str(bare)],env=GIT_ENV)
        run(["git","--git-dir="+str(bare),"pack-refs","--all","--prune"],env=GIT_ENV)
        assert (bare/"packed-refs").is_file()
        assert (bare/"refs").is_dir()
        archive=tmp/"fixture.tar.gz"
        with tarfile.open(archive,"w:gz") as tf:tf.add(root,arcname="fixture")
        extracted,_=extract_source_outer(archive,tmp/"expanded","fixture")
        assert (extracted/"repo.git"/"refs").is_dir(),"Empty Git refs directory lost in extraction"
        out=tmp/"out";out.mkdir();a=Audit(out)
        status,commit,tree,count=a.inspect_git("fixture",extracted/"repo.git","git+https://example.invalid/repo.git#commit="+pin,"1.0-1")
        assert status=="VCS_PIN_RESOLVED" and commit==pin and count==1
        print("PASS: archived bare Git packed-ref fixture, directory preservation and exact commit connectivity")
def main():
    if len(sys.argv)!=2:raise SystemExit("Usage: Verify-SourceInputs.py OUTPUT | --validate-only")
    lock=read_tsv(LOCK);pkgs=read_tsv(HERE/"packages.tsv");groups=validate(lock,pkgs);packages={p["Package"]:p for p in pkgs}
    assert all(packages[r["Package"]]["Version"]==r["Version"] for r in lock)
    if sys.argv[1]=="--validate-only":
        print("PASS: exact lock: 38 packages, 32 source bases, matching verified PKGBUILD hashes");test_packed_git_archive();return
    if (os.environ.get("GITHUB_ACTIONS"),os.environ.get("GITHUB_REPOSITORY"),os.environ.get("GITHUB_REF")) != ("true","jamesskala/wsjt-z","refs/heads/compliance/rc2-source-collection"):
        raise SystemExit("Hosted read-only source collector branch only")
    out=Path(sys.argv[1]).resolve();out.mkdir(parents=True,exist_ok=True)
    if any(out.iterdir()):raise SystemExit("Output must be empty")
    a=Audit(out)
    graphics={r["PayloadPath"]:r["SHA256"] for r in read_tsv(HERE/"payload-license-matrix.tsv") if r["EvidenceStatus"]=="ORIGIN_TO_VERIFY"}
    for key,rows in sorted(groups.items()):
        with tempfile.TemporaryDirectory(prefix="rc2-source-input-") as t:a.source_group(rows,Path(t))
        a.write_results()
    for r in lock:
        with tempfile.TemporaryDirectory(prefix="rc2-binary-notices-") as t:a.binary_package(r,packages[r["Package"]],Path(t),graphics)
        a.write_results()
    project_ok=a.project_notices()
    a.finish()
    if not project_ok:raise SystemExit(1)
if __name__=="__main__":main()
