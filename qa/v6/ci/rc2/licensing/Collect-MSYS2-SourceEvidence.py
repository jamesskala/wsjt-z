#!/usr/bin/env python3
"""RC2 READ-ONLY source audit. Never install or execute downloaded packages or recipes."""
from __future__ import annotations
import csv, hashlib, json, os, re, subprocess, sys
from pathlib import Path
from urllib.parse import quote

HERE = Path(__file__).resolve().parent
MIRRORS = ("https://mirror.msys2.org/mingw", "https://repo.msys2.org/mingw")
GOOD = re.compile(r"^[A-Za-z0-9_.+~:-]+$")
SHA = re.compile(r"^[0-9a-f]{64}$")
def read_tsv(path):
    with open(path, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))
def write_tsv(path, rows, fields):
    with open(path, "w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, delimiter="\t", fieldnames=fields, lineterminator="\n")
        w.writeheader(); w.writerows(rows)
def sh(args, *, timeout=180, binary=False, check=True):
    p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    if check and p.returncode:
        raise RuntimeError(f"{args[0]} exit {p.returncode}: {p.stderr.decode('utf-8','replace')[-500:]}")
    return p.stdout if binary else p.stdout.decode("utf-8", "replace")
def fetch(folder, filename, destination):
    if not GOOD.fullmatch(filename) or "/" in filename:
        raise ValueError("unsafe archive filename")
    if destination.is_file():
        # Only reuse files in this run's newly-created scratch cache.
        return "cached"
    for host in MIRRORS:
        url = host + "/" + folder + "/" + quote(filename, safe="~+-._")
        part = destination.with_suffix(destination.suffix + ".part")
        p = subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location",
                            "--proto", "=https", "--proto-redir", "=https", "--retry", "2", "--connect-timeout", "20", "--max-time", "300",
                            "--max-filesize", "1500000000", "-o", str(part), url],
                           capture_output=True, timeout=950)
        if p.returncode == 0 and part.is_file() and part.stat().st_size > 0:
            part.replace(destination)
            return url
        part.unlink(missing_ok=True)
    raise RuntimeError(f"Exact archive not available from configured mirrors: {filename}")
def sha_file(path):
    with path.open("rb") as f:
        h=hashlib.sha256()
        for b in iter(lambda:f.read(1048576),b""): h.update(b)
        return h.hexdigest()
def pkg_fields(text):
    data = {}
    for line in text.splitlines():
        if " = " in line and not line.startswith("#"):
            k,v = line.split(" = ",1)
            if k not in data: data[k] = v
    return data
def normalize_version(s):
    return re.sub(r"^([0-9]+):",r"\1~",s)
def member(archive, path):
    return sh(["bsdtar","-xOf",str(archive),path],binary=True)
def member_name(listing, wanted):
    found=[x for x in listing if x.removeprefix("./")==wanted]
    if len(found)!=1: raise RuntimeError(f"Missing or ambiguous archive member: {wanted}")
    return found[0]
def validate_inputs(packages, owners):
    names={p["Package"]:p for p in packages}
    assert len(packages)==len(names)==38, "Expected the exact 38 reviewed package records"
    assert len(owners)==58 and len({r['PayloadPath'] for r in owners})==58
    for p in packages:
        assert all(GOOD.fullmatch(p[k]) for k in ("Package","Version","Architecture"))
        assert p["Package"].startswith("mingw-w64-ucrt-x86_64-") and p["Architecture"]=="any"
        assert sum(r["OwnerCandidate"]==p["Package"] for r in owners)==int(p["ExactDLLs"])
    for r in owners:
        assert r["Status"]=="EXACT_MATCH" and r["OwnerCandidate"] in names
        assert r["PackageVersion"]==names[r["OwnerCandidate"]]["Version"]
        assert SHA.fullmatch(r["SHA256"]) and r["PackageFile"].startswith("/ucrt64/")
        assert ".." not in r["PackageFile"].split("/")
    return names

def signature(archive, sig, report):
    # Require successful cryptographic verification AND a fully trusted pacman key.
    p = subprocess.run(["gpg","--homedir","/etc/pacman.d/gnupg","--batch","--no-tty",
                        "--status-fd","1","--verify",str(sig),str(archive)],
                       capture_output=True,timeout=120)
    status=p.stdout.decode("utf-8","replace")
    report.write_text(status+"\n"+p.stderr.decode("utf-8","replace"),encoding="utf-8")
    if p.returncode or not re.search(r"^\[GNUPG:\] VALIDSIG ",status,re.M) or not re.search(r"^\[GNUPG:\] TRUST_(FULLY|ULTIMATE)(?:\s|$)",status,re.M):
        raise RuntimeError("Package signature/trust not verified; inspect signature report")
    if re.search(r"^\[GNUPG:\] (?:REVKEYSIG|EXPKEYSIG|EXPSIG|BADSIG|ERRSIG|KEYEXPIRED)\b",status,re.M):
        raise RuntimeError("Package signature has expiration/revocation/error evidence")
    return re.search(r"^\[GNUPG:\] VALIDSIG ([A-Fa-f0-9]+)",status,re.M).group(1)

def main():
    if len(sys.argv) not in (2,3): raise SystemExit("Usage: Collect-MSYS2-SourceEvidence.py OUTPUT [--validate-only]")
    packages=read_tsv(HERE/"packages.tsv"); owners=read_tsv(HERE/"dll-owners.tsv")
    validate_inputs(packages,owners)
    if len(sys.argv)==3:
        if sys.argv[2]!="--validate-only": raise SystemExit("Unrecognized option")
        print("PASS: 38 exact package records and 58 matching payload entries");return
    # Prevent accidental runs on the user's machine or on unrelated repositories/branches.
    if (os.environ.get("GITHUB_ACTIONS"),os.environ.get("GITHUB_REPOSITORY"),os.environ.get("GITHUB_REF")) != ("true","jamesskala/wsjt-z","refs/heads/compliance/rc2-source-audit"):
        raise SystemExit("Hosted audit branch only; read-only review on local machines uses --validate-only")
    out=Path(sys.argv[1]).resolve(); out.mkdir(parents=True,exist_ok=True)
    if any(out.iterdir()): raise SystemExit("Audit output must be fresh/empty")
    records=out/"records"; records.mkdir()
    # Downloads live OUTSIDE the uploaded report directory; never upload package bytes.
    cache=out.parent/"rc2-source-audit-downloads"; cache.mkdir(exist_ok=False)
    rows=[]; file_rows=[]; sources={}
    for p in packages:
        name,version,arch=p["Package"],p["Version"],p["Architecture"]
        row=dict(Package=name,Version=version,PackageSHA256="",Signer="",PackageBase="",BuildInfoRecipeSHA256="",SourceOnlyURL="",SourceOnlySHA256="",IncludedRecipeSHA256="",ExactPayloadMatches="0",ExpectedPayloadMatches=p["ExactDLLs"],Status="OPEN",Detail="")
        d=records/name; d.mkdir()
        try:
            fn=f"{name}-{version}-{arch}.pkg.tar.zst"; archive=cache/fn; sig=cache/(fn+".sig")
            fetch("ucrt64",fn,archive);fetch("ucrt64",fn+".sig",sig)
            row["PackageSHA256"]=sha_file(archive)
            row["Signer"]=signature(archive,sig,d/"signature.txt")
            listing=sh(["bsdtar","-tf",str(archive)]).splitlines()
            pi=member(archive,member_name(listing,".PKGINFO")).decode("utf-8","replace")
            bi=member(archive,member_name(listing,".BUILDINFO")).decode("utf-8","replace")
            (d/"PKGINFO.txt").write_text(pi,encoding="utf-8");(d/"BUILDINFO.txt").write_text(bi,encoding="utf-8")
            info=pkg_fields(pi); build=pkg_fields(bi)
            if info.get("pkgname")!=name or normalize_version(info.get("pkgver",""))!=version or info.get("arch")!=arch:
                raise RuntimeError("Signed archive pkgname/version/architecture differs from reviewed runner")
            base=info.get("pkgbase") or build.get("pkgbase")
            if not base or not GOOD.fullmatch(base) or not base.startswith("mingw-w64-"):
                raise RuntimeError("Could not establish signed package base")
            row["PackageBase"]=base
            row["BuildInfoRecipeSHA256"]=build.get("pkgbuild_sha256sum","")
            notices=[x for x in listing if re.search(r"(?:^|/)(?:licenses?|licences?|copying|copyright|notice)(?:[/._-]|$)",x,re.I)]
            (d/"notice-paths.txt").write_text("\n".join(notices)+"\n",encoding="utf-8")
            # Hash actual embedded package DLLs against successful RC2 installer payload.
            for item in (x for x in owners if x["OwnerCandidate"]==name):
                member_path=member_name(listing,item["PackageFile"].lstrip("/"))
                actual=hashlib.sha256(member(archive,member_path)).hexdigest()
                file_rows.append(dict(Package=name,PayloadPath=item["PayloadPath"],ExpectedSHA256=item["SHA256"],ActualSHA256=actual,Status="MATCH" if actual==item["SHA256"] else "MISMATCH"))
                if actual!=item["SHA256"]: raise RuntimeError("Signed archive file does not match RC2 payload: "+item["PayloadPath"])
                row["ExactPayloadMatches"]=str(int(row["ExactPayloadMatches"])+1)
            # For the NSIS graphics only, locate exact byte matches by basename if present.
            if name.endswith("-nsis"):
                graphics=[x for x in read_tsv(HERE/"payload-license-matrix.tsv") if x["EvidenceStatus"]=="ORIGIN_TO_VERIFY"]
                for x in graphics:
                    candidates=[n for n in listing if n.rsplit("/",1)[-1].lower()==x["PayloadPath"].rsplit("/",1)[-1].lower()]
                    matches=[n for n in candidates if hashlib.sha256(member(archive,n)).hexdigest()==x["SHA256"]]
                    file_rows.append(dict(Package=name,PayloadPath=x["PayloadPath"],ExpectedSHA256=x["SHA256"],ActualSHA256=x["SHA256"] if matches else "",Status="MATCH" if matches else "ORIGIN_OPEN"))
            sfn=f"{base}-{version}.src.tar.zst"; src=cache/sfn
            if sfn not in sources:
                url=fetch("sources",sfn,src)
                slist=sh(["bsdtar","-tf",str(src)]).splitlines()
                recipe_paths=[x for x in slist if x.rsplit("/",1)[-1]=="PKGBUILD"]
                if len(recipe_paths)!=1: raise RuntimeError("Ambiguous/missing PKGBUILD in source-only archive")
                recipe=member(src,recipe_paths[0])
                sources[sfn]=(url,sha_file(src),hashlib.sha256(recipe).hexdigest(),slist)
            url,ssha,rsha,slist=sources[sfn]
            row.update(SourceOnlyURL=url,SourceOnlySHA256=ssha,IncludedRecipeSHA256=rsha)
            (d/"source-archive-contents.txt").write_text("\n".join(slist)+"\n",encoding="utf-8")
            if not SHA.fullmatch(row["BuildInfoRecipeSHA256"]) or row["BuildInfoRecipeSHA256"]!=rsha:
                raise RuntimeError("PKGBUILD not verified against signed package BUILDINFO")
            row["Status"]="PACKAGE_AND_RECIPE_VERIFIED"
            row["Detail"]="Source-only archive is not proof of complete corresponding source; upstream source, patches, license choices and relink route still require review."
        except Exception as e:
            row["Status"]="OPEN"
            row["Detail"]=str(e).replace("\r"," ").replace("\n"," ")[:500]
        rows.append(row)
        print(name,version,row["Status"],row["Detail"],flush=True)
        write_tsv(out/"package-source-results.tsv",rows,list(rows[0]))
        write_tsv(out/"payload-archive-comparison.tsv",file_rows,["Package","PayloadPath","ExpectedSHA256","ActualSHA256","Status"])
    verified=sum(r["Status"]=="PACKAGE_AND_RECIPE_VERIFIED" for r in rows)
    matches=sum(int(r["ExactPayloadMatches"]) for r in rows)
    txt=f"Package/recipe verification: {verified}/{len(rows)}\nOriginal RC2 DLL file byte matches: {matches}/58\nRELEASE HOLD: even a perfect count does not demonstrate complete corresponding source or license approval.\n"
    (out/"RESULT.txt").write_text(txt,encoding="utf-8")
    print(txt,flush=True)
    if verified!=len(rows) or matches!=58: raise SystemExit(1)
if __name__=="__main__": main()
