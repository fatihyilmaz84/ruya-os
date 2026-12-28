#!/usr/bin/env bash
# modes: check service policy fd inplace xdev import scan zips signature ntfs room progress access drive-access drive-attach drive-location drive-change drive-move drive-eject drive-check drive-door manage ident art default-app clean seed seedids seedart
# needs: profile check policy drive-door default-app
# (policy calls GameData1 as the signed-in profile's user; vm-queue.ps1 reads this line)
# needs: stick check import scan zips signature
# (a formatted exFAT stick that Devices1 lists mounted: vm-queue.ps1 hot-plugs one before these modes, RUY-1762; check runs both)
# Checks ruya-gamedata (org.ruyaos.GameData1, the console's one shared ROM collection; ADR-048 A5, A8,
# A10; RUY-1153) inside a running VM or on the Dell, as root. The RUY-1152 spike's stand-in version of
# this check is scripts/spikes/rom-fd/spike-check.sh. Modes:
#   check    (default) every mode below. Its art mode's DeleteArtwork EMPTIES /var/lib/ruyaos/romart: since RUY-1797 the
#            covers ruya-gamedata fetched are gone after a check (with artwork on it fetches them again; on the Dell
#            that is one helper run per identified entry; art holds artwork off meanwhile, so none runs before it puts
#            the setting back). vm-platform-check.sh manage does the same through the manager
#            door's DeleteArtwork (RUY-1834), with this script's seed
#   service  the unit is active, every uid of it is ruya-gamedata's, CapEff, CapPrm, CapBnd and CapAmb are
#            0, its network namespace has lo only, it is not dumpable (its own uid cannot open
#            /proc/<pid>/root), /var/lib/ruyaos/roms and /var/lib/ruyaos/gamedata are 0700 ruya-gamedata,
#            systems.toml is 0644 root, the view /run/ruya-gamedata/ro is read-only in its namespace,
#            ListSystems answers ok with at least 10 systems; prints its exposure (vm-security-check.sh
#            holds it to the baseline)
#   policy   root and ruya-shell may call ListSystems; ruya-platform may call ListEntries, OpenEntry and SetHeld
#            (an answer from the service, not AccessDenied), ListJobs, CancelJob and ImportAvailable (the
#            manager door's, RUY-1677) and not ListSystems, CountEntries, Import or Delete
#            (the shell's, RUY-1313; root and ruya-shell get an answer); ruya-library may call
#            ListEntries and none of the others (RUY-144, Library1's ROM items); the signed-in profile's
#            user is AccessDenied; a sandbox's bus (xdg-dbus-proxy with Flatpak's filter for an app whose
#            one bus permission is --system-talk-name=org.ruyaos.Platform1) answers ServiceUnknown
#   fd       plants entries in the collection and the index (the service restarted around it), then
#            OpenEntry as root: a good member arrives O_RDONLY, reopens read-only and never for writing
#            (EROFS as root: the fd carries the read-only view; EROFS or EACCES as nobody); a set of three
#            arrives in order; a 0666 file, a file a profile uid owns, one a guest uid owns, a symlink and
#            a FIFO are refused ("failed", nothing handed out, the journal names why); an entry of 129
#            members is left out of the index (not-found, the journal says so)
#   inplace  a drive mounted after the service started (a tmpfs over the collection, rw): it reaches the
#            service's view read-write (ADR-048 A10 point 2: later mounts propagate in with their own
#            flags), and the fd rule is then the guard: a 0666 file and a profile-owned file on it are
#            refused, a good file's fd does not reopen for writing as nobody (EACCES)
#   xdev     mounts made below the collection after the service started never lend it an fd (ADR-048 A10
#            point 1, RUY-1344: every fd is held to the view root's unique mount id, not st_dev): a folder
#            from outside roms/ (same file system) bound onto roms/<sys>/<entry> and a file bound over a
#            member are refused ("failed", nothing handed out) and the journal names the other mount
#   import   the ROM import helper ruya-romimport@ (ADR-048 A11 points 4-5, RUY-1309): its socket is active
#            and 600 ruya-gamedata, the staging folder /var/lib/ruyaos/romstage is 2770
#            ruya-gamedata:ruya-romstage and both users are in that group, the unit as systemd reads it
#            (User=ruya-romimport, no capability, PrivateNetwork, no address family, MemoryMax=512M,
#            RuntimeMaxSec=1h, one task, a syscall filter with recvmsg, sendto and getsockopt but no
#            socket, connect, bind, listen or accept); then one import job as ruya-gamedata over a fixture
#            drive (a loose file, a headered .smc, hashed after its 512-byte copier header (ADR-048 A23), a cue of three tracks, an m3u of two discs, a gdi set whose
#            audio track is its largest (ADR-048 A26), a cue whose Saturn track is behind a pregap and is not its largest
#            (A29: its boot track and the byte of INDEX 01), a zip holding a cue set, a
#            symlink, a cue with a missing track): one entry per set with its members and the primary
#            hash, the named problems (link-or-device, unsafe-path, nested-archive, member-missing),
#            every staged file 640 ruya-romimport:ruya-romstage and named by a number; root is refused
#            (not-the-peer), nobody cannot connect, and the helper's journal has the job's totals and one line
#            per problem naming it, the file and the entry (RUY-1868), and names no file that is no problem;
#            prints its exposure. Then over the bus (RUY-1384, ADR-048 A11 point 5), with a BLANK USB stick
#            Devices1 lists removable and mounted (QEMU: -drive if=none,id=u,file=stick.img,format=raw -device
#            usb-storage,drive=u, a vfat or exFAT image; the Dell: a stick plugged in; none: SKIP): ImportAvailable
#            is true, an Import without an owner is not-allowed and of an unlisted volume not-found; the fixture
#            (without the symlink) written onto the stick and ruya-shell's Import of it answers ok and a job id;
#            ListJobs shows it finished ok, its owner and no `mine`; busctl monitor saw
#            EntriesChanged with the seven ids and JobChanged with the owner and the final state; ManageList as
#            ruya-platform lists the nes and the snes file, the gdi under dreamcast, the pregap cue under saturn and the
#            three other sets (one entry each, needing a system), ListEntries the four with a system, and the headered .smc by its dump's sha1 with `header` 512; the job
#            counts seven added and three problems, which JobProblems names to ruya-shell (ruya-platform is
#            AccessDenied) and ListJobs does not; a second import of the stick counts seven duplicates and none
#            added (RUY-1960); CancelJob by another profile is not-allowed, by the owner ok; the entries are
#            deleted. Then (ADR-048 A25 point 3, RUY-2060) a zipped .nes beside a loose .gb on the stick,
#            scanned and imported with `systems` ["nes"]: the index gains the zipped cartridge alone; it is deleted and the fixture removed again
#   scan     the helper's scan (ADR-048 A16 point 2, RUY-1744): the import's fixture drive plus a README.txt
#            and a cover.jpg, scanned as ruya-gamedata (the request with the drive's folder alone): one
#            SCANENTRY per entry with its group (nes for the loose file, "-" for the sets that need a system),
#            its members and sizes, the m3u's disc count 2; the cue with a missing track INCOMPLETE by its stem
#            and the missing file; the problems as in import; SCANDONE with 2 not games, 1 incomplete, 3
#            problems; no import message and the staging folder unchanged; root refused; the journal has the
#            scan's totals and a line per problem (RUY-1868), and names no file that is no problem. Then the owner's
#            boot-tree stick (ADR-048 A20, RUY-1871: a boot tree, a Linux live ISO, notes.md, documents, pictures, a
#            zip of documents and real-shaped games of four systems) scanned and imported by the helper: the five
#            entries (nes, gba, saturn, gamecube; notes.md is no game since RUY-1903), none that needs a system,
#            12 not games, no problem; the import stages the games' 5 files only. Then over the bus (RUY-1745, ADR-048 A16), whatever the
#            stick: as ruya-platform Scan, ScanResult and CancelScan are AccessDenied; with the BLANK stick of `import`
#            (none: SKIP) and an nes entry planted in the collection (the service restarted around it), the architect's
#            drive written onto it (an nes file, a gb file, a cue of three tracks, an m3u whose disc 2 is missing, a
#            README.txt, a cover.jpg, a zip holding an sfc, an encrypted zip, and dup.nes, the planted entry's name
#            and size): ruya-shell's Scan answers ok and a scan id; ScanResult ends finished ok with exactly 13 files,
#            4 folders, 4 games and their bytes, 1 duplicate, 2 not games, 1 incomplete, 1 problem, the rows nes, snes,
#            gb and "" (the cue) in that order, the m3u incomplete by its stem and its missing disc, the encrypted zip
#            its one ScanProblem record (its path from the drive's root, no member, unsupported, unsupported-archive;
#            RUY-1885, A16 point 12); no job folder in the
#            staging folder, and the bytes of the staging folder and the collection, the index, the job table and
#            pending.json unchanged (the service's writable places: /var as a whole moves with the journal); a second
#            Scan replaces the first (not-found); Import of that second scan with `systems` ["gb"] ends ok and the
#            index gains exactly the gb entry (deleted again), the scan taken (not-found); CancelScan drops the held scan (ok, then not-found); the stick
#            unmounted under the service (an unplug, as root) drops a third scan (ScanResult not-found), and once it
#            is mounted again Import of that scan is not-found; busctl monitor saw ScanFinished once per scan
#   zips     the ROM zip profile (RUY-1868, ADR-048 A11 point 5): on the stick `import` uses (none: a folder of the
#            check's work folder instead) a TorrentZip zip of one gba game as No-Intro sets come (the end-record
#            comment TORRENTZIPPED-<crc>, deflated with flag 0x2, made by MS-DOS, the fixed date) and a 7z of one nes
#            game; the helper's scan as ruya-gamedata lists both games (gba, nes) and no problem, its import stages
#            both entries and no problem, and the helper's journal has both totals with 0 problems and no problem line
#   signature disc images filed by their signature (ADR-048 A18, RUY-1899; A19, RUY-1900): on the stick `import` uses
#            (none: a folder of the check's work folder, and the bus part is SKIP) Signed.iso, a sparse synthetic xiso
#            (the xdvdfs volume descriptor at 0x10000, its root at sector 0x108 naming default.xbe, zero elsewhere),
#            Ps1.bin, a synthetic PlayStation disc in raw Mode 2 Form 1 sectors (the iso9660 system identifier
#            PLAYSTATION, a SYSTEM.CNF with a BOOT line), and Ps2.iso, a synthetic PS2 disc in 2048-byte sectors (the
#            same identifier, a SYSTEM.CNF with a BOOT2 line); the helper's scan as ruya-gamedata lists them as groups
#            xbox, psx and ps2 and no problem; then ruya-shell's Scan of the stick has the rows ps2, psx and xbox,
#            Import of that scan with `systems` ["xbox", "psx", "ps2"] ends ok, the index gains exactly the three
#            entries, each under its system, and each file is in the collection's <system>/<id>/ (deleted again). On
#            the Dell, the owner's Burnout xiso on the stick lands in xbox the same way (by hand)
#   ntfs     an NTFS drive (RUY-2203): udisks mounts it through ntfs-3g (fuseblk), whose fstatfs magic is every FUSE
#            file system's. A disk of its own, no stick: the kernel's scsi_debug module makes a removable 64 MiB one
#            in RAM, nothing else is ever written to. Twice, with a clean volume and with one whose dirty flag is set
#            (a drive pulled out without ejecting; the ntfs3 driver does not mount it): Devices1 lists it mounted,
#            findmnt says fuseblk, ruya-shell's Scan lists its one nes game, Import of that scan ends ok with the
#            game added (deleted again). The module is unloaded at the end and on exit
#   room     how much /var an import needs (RUY-2204): a 1 GiB nes game, sparse on the ntfs mode's disk, is scanned (its
#            row's `room` is its size) and imported; while the mover files it (its hidden set folder is there), the used
#            space of the collection's file system is at most its size and 384 MiB above what it was before the import
#            (cloning a 4 GiB file took up to 198 MiB more on the Dell). That proves that the filed game shares the
#            staged one's blocks: a mover that writes it again uses 2 GiB. It does not measure the helper while it still
#            writes the staged file. Meanwhile a writer that has held the staged file open since the helper made it writes
#            into it once the filed one is whole (ADR-048 A11 point 4): the filed game keeps its old bytes. Needs
#            3.75 GiB free; the game is deleted again
#   progress a large game's import tells how far it is (RUY-1877): a 400 MiB nes game, real bytes on a disk of the ntfs
#            mode's kind that is slowed after the scan (scsi_debug's ndelay: 30 ms for each command) with the page cache
#            dropped, imported as the sheet does it. The JobChanged of its `copy` say, from the first, the whole size as
#            bytes_total; more than two different bytes_done between nothing and all, never a lower one after a higher;
#            the percent of those bytes; a rate and a time left. The game is deleted again. Needs about 460 MiB of RAM for the disk and
#            2.5 GiB free (the game above the 2 GiB the service keeps)
#   access   what the image gives the import before any code runs (ADR-048 A11.4 and A11.5, RUY-1449): the
#            media folder /run/media/ruya-shell is 750 root:root with the ACL entries user:ruya-shell:r-x and
#            user:ruya-gamedata:--x; ruya-shell lists it, ruya-gamedata (in the service's namespace) cannot
#            list it but opens a loop-mounted vfat stick's mount_point by path (O_DIRECTORY|O_NOFOLLOW) and
#            reads a file on it; the unit has its three ReadWritePaths= and the helper unit
#            Group=ruya-romstage with no supplementary group; gamedata makes a job folder in the staging
#            folder (mkdir, fchmod 0770: 770 ruya-gamedata:ruya-romstage), a file written as the helper
#            (ruya-romimport, group ruya-romstage, umask 0027) is 640 ruya-romimport:ruya-romstage, gamedata
#            reads it and removes the job folder. It cannot prove what the unit's sandbox does to those calls:
#            gd_probe (nsenter -m + setpriv) takes the unit's mount namespace, uid and groups only, not its
#            seccomp filter (RestrictSUIDSGID, @system-service), NoNewPrivileges, capability bounds or UMask,
#            and stage-write runs as the helper's uid and group outside its unit; a pass is not proof that
#            mkdir + fchmod(0770) works under RestrictSUIDSGID. The real helper runs in `import`, the real
#            gamedata job folder with RUY-1384.
#   drive-access  the drives ruya-gamedata may write to (ADR-048 A42.3, RUY-2233): ruya-media has ruya-shell and
#            ruya-gamedata as its only members and the running service has the group. Then an exFAT, an NTFS and a FAT
#            volume in turn, each on a disk of the ntfs mode's kind, the only one written to: Devices1 lists it with its
#            fs_uuid (blkid's), it is mounted nosuid, nodev and noexec, its folder 775 ruya-shell:ruya-media, and a file
#            ruya-shell writes is 644; as the running service (its mount namespace, uid and very groups) a folder and a
#            file are made, renamed and removed, the file 644 and closed to it for writing once made; the drive's folder
#            handed as a descriptor to the import helper's user and to a profile's gives them reading alone. The service
#            is restarted with the drive in and does the same again; and with the drive's own folder over the
#            collection, OpenEntry of a game on it answers its fd (the fd rule), which nobody reopens for writing. The
#            disk goes at the end, so the service's namespace does not hold it. As `access`, it cannot prove what the
#            unit's syscall filter does to those calls
#   drive-attach  a location on a drive (ADR-048 A42 points 1 and 4 to 7, RUY-2234): an exFAT volume of the same kind of
#            disk with the console's folder, its marker and one game, which a planted index names by the volume's fs_uuid.
#            The service finds it at its start: ListLocations has it present, with free bytes, the game is available and
#            OpenEntry answers its fd, which nobody reopens for writing; the service holds nothing open on the drive.
#            Unplugged, the location and the game stay listed, not there, and OpenEntry and Delete answer unavailable. A
#            volume formatted again with the same label, folder and marker is not it (another fs_uuid). The first volume
#            back, found while the service runs, is it again. busctl monitor saw EntriesChanged name the game in `changed`
#            and LocationsChanged, each time it went and came
#   drive-location  the shell adds and removes a location on a drive (ADR-048 A42.1, RUY-2235): an exFAT, a FAT and an NTFS
#            volume in turn, each on a disk of the same kind with files of a player's own. LocationDrives says free; AddLocation
#            answers a new id, the marker RuyaOS/ROMs/ruyaos-location.json has it, ListLocations has it present with free
#            bytes and LocationDrives says added. Added again it is the same location, also after the drive went and came;
#            unplugged it is listed, not present, and RemoveLocation works then. The drive back is free again, its marker is
#            still there and adding it takes the same id over; removed with the drive in, the marker stays too. The player's
#            files are the same after each step. This runs in the unit itself, so its syscall filter has what the marker's
#            write needs (syncfs, renameat2, fsync)
#   drive-change  games on a drive are filed and deleted (ADR-048 A42 points 7 to 9, RUY-2236): an exFAT, a FAT and an NTFS
#            volume in turn, each with the console's folder, two games a planted index names there, a set folder no index names
#            and a player's own files. SetSystem moves the one game to a system that has no folder there yet, Delete removes
#            the other, and the plan (pending.json) is empty after each. The same after the drive went and came. Then a Delete
#            that was cut short is planted, the set under its hidden name and the plan naming it: the service's start, with
#            the drive out, keeps the plan, and the drive back has the game in its folder again, available. All other files
#            are the same after each step. This runs in the unit itself, as the owner of none of the files (no chmod) and in
#            its syscall filter (syncfs, renameat2)
#   drive-move  games move between the console and a drive (ADR-048 A42 point 8, RUY-2277): an exFAT, a FAT and an NTFS volume
#            in turn, with a player's own files, a game of $mv_mib MiB and a set of two files. To the drive and back their
#            sha1 are the same. The drive is slowed (as progress does) and pulled out (its scsi device is deleted: nothing is
#            unmounted or flushed) while the big game is copied from it, to it, and while the copy is read back (its third read waits for
#            that: vm-roms-probe.py pull-at-read), and in the
#            moment the index names the new place; the service is killed (SIGKILL) while it copies either way; a move is
#            cancelled; a file of 4 GiB that is all hole is refused (FAT: too-big by the job; else no-space, no job) and the drive
#            is made read-only. A Move with an open game is in-use and one the drive has no room for is no-space, both without a
#            job (RUY-2307). Then the drive
#            is pulled out while $many_n small games are copied from it: the job ends drive-gone and blames no game. After each,
#            with the drive in: the index has the game once, that copy is whole and opens, nothing of it is anywhere else, the
#            plan is empty and the player's files are the same. A killed job is known as interrupted. The copy's read-back is
#            counted at the disk (judged on exFAT and FAT, printed on NTFS), and on NTFS it is printed whether the fsync of
#            a folder is enough for a rename in it. This runs in the unit itself, so its syscall filter has what the move
#            needs (fadvise, syncfs). It cannot prove what a drive's own write cache does: this disk has none
#   drive-eject  a drive with games is ejected (02 1.12, RUY-2297): an exFAT volume with a game of drive-move moved to it. The
#            shell's Eject (Devices1) is busy while a file of the game is open, and again while the big game is moved to the
#            drive: the volume stays mounted and the move runs on. After CancelJob, once the job has ended, Eject is busy no more and the
#            volume is not mounted, so nothing of ruya-gamedata keeps a drive after its job's end; the big game is whole in
#            the console. It cannot prove that the drive's power goes off: the kernel made this disk, the answer is printed
#   drive-check  a drive that holds games already is added (ADR-048 A42.11, RUY-2289): an exFAT and an NTFS volume in turn,
#            with the games of drive-move moved to it. RemoveLocation, then AddLocation answers the same location and a job,
#            whose real helper reads them: they are listed under the same ids, whole, and open. Beside them lie a set whose
#            id a game of the console has, the hidden folder of a cut change, a folder of no system and (NTFS) a link in a
#            set's place, and an empty folder in one's: each is one problem by its code. The service sees the drive's device in
#            /sys, by which it tells a pulled drive from a bad file. Added again there is no job but for those. The drive slowed, the
#            check is cancelled, the drive pulled out while it is read (the job ends drive-gone and calls no game unreadable)
#            and the service killed, and the drive pulled out once more with $many_n small games on it, which must not be named
#            in the moment before its mount goes; added again after each, the games are all there. The import helper's user cannot write
#            to a set's folder it holds. Every file and folder of the drive is the same after each step
#   drive-door  what an app that reads ROMs sees of a drive (ADR-048 A42.1, RUY-2239; not part of check: it installs
#            vm-platform-check.sh's fixture apps and sources that file for them, so that file and the probes it names must be
#            next to this one, as the queue copies them): drive-attach's exFAT volume with its one game, and two sandboxed
#            apps at the ROM door, launched through Session1. The one allowed roms.nes lists the game as available and
#            OpenRom gives its bytes; with the drive pulled out (as drive-move does it) the game is still listed, `available`
#            false, and OpenRom is unavailable; with the drive back it opens again. Its record has the ROM record's keys and
#            no other at each step. The app without a grant is not-allowed at each step, for the game and for an id no entry
#            has, and an id no entry has is not-allowed to the first app too. Neither app was sent a signal of Platform1
#            but Lifecycle's by the time it heard a Resume the door sent after all that (the fence). While A has the game open the
#            shell's Move of it is in-use, also after a restart of the service; once A ended it can go to the console (RUY-2307). CountMove, the numbers
#            of the shell's card (RUY-2290), has the game while its drive is in and counts it as away when it is out. Then the
#            ROM Manager, launched for the signed-in admin, asks for a Move of the game to the console, twice, and root plays
#            the shell: refused, it hears cancelled and nothing moved; confirmed, it hears ok with the job, and the game is
#            whole in the console and gone from the drive. Apps, key and drive are
#            removed at the end and on exit; after a drive-door that was killed, `clean` removes the apps and, with a profile signed in, the key
#   manage   the ROM Manager's members (ADR-048 A12.2; RUY-1366, RUY-1399): every member GameData1.xml marks
#            org.ruyaos.Caller "shell" (CountEntries, Delete, Move, CountMove, LocationDrives, AddLocation, RemoveLocation, Import, Scan,
#            ScanResult, CancelScan) is AccessDenied
#            as ruya-platform and answered by the service as ruya-shell (Move for a word that is
#            no location, so nothing moves); ruya-platform's forwarded members ManageList, ManageSystems,
#            Candidates, GetSettings, SetSetting (an unknown key, nothing written), ListLocations, FixMatch and
#            SetSystem answer; then on a test collection (a cue set that needs a system, a nes file and a copy of it
#            that needs a system, the service restarted around it) as root: one SetSystem call (ADR-048 A36,
#            RUY-1872) files the set under nes (its folder moves whole) and keeps the copy (duplicate, the nes file
#            its twin) and an id no entry has (not-found), FixMatch retitles the file, Delete answers the three
#            ids, their folders are gone and the index no longer names them
#   ident    identification through the ROM fetch helper (ADR-048 A14, RUY-1418; needs the Internet): the unit keeps
#            PrivateNetwork=yes and AF_UNIX only; with artwork off (SetSetting) a restarted service with an
#            unidentified nes entry and no table fetches nothing (no table, its journal says so, the helper's journal
#            has no `dat nes`); artwork on makes it fetch the table through the helper's path socket (kept 600
#            ruya-gamedata as dat-nes.table, its journal line), the unknown sha1 stays unidentified; an entry planted
#            with the table's first row's sha1 is matched offline at the next start (match and title the row's in
#            index.json, its journal line) and the kept table is not fetched again. The table and the setting are
#            put back
#   art      the box art folder (ADR-048 A14, RUY-1796): /var/lib/ruyaos/romart is 2750 ruya-gamedata:ruya-shell; a
#            file written into it as ruya-gamedata the way the store writes one (umask 077, then fchmod 0640) is 640
#            ruya-gamedata:ruya-shell (the folder's setgid gives the group); ruya-shell opens it, a profile uid cannot
#            (EACCES); with two planted entries (the service restarted around them) ListEntries carries the planted
#            file's token as `art` and "" for the other, a planted snap's as `art_snap` and a title picture's as
#            `art_title`, which ManageList does not name (RUY-1952); OpenArt (a batch, ADR-048 A33) of the two, of an id no entry has and
#            of the first again answers ok with one record, the file's id and token and one O_RDONLY fd of it that
#            never reopens for writing (EROFS: the fd carries the read-only view /run/ruya-gamedata/art), ok and
#            nothing when none of the ids has art, invalid-argument for one that is not an id among good ones and for
#            none, each with no fd at all (RUY-1826), and the service is still active after them; ruya-platform may call
#            OpenArt and DeleteArtwork (its method_callers), a profile uid may not; DeleteArtwork as ruya-platform
#            answers ok and EMPTIES THE FOLDER (every entry's art: it is rebuildable) and ListEntries then carries "".
#            Artwork is off for the mode (nothing is fetched into the folder meanwhile) and put back on every exit
#            (lib/vm-artwork.sh)
#   clean    removes what fd, inplace, xdev, manage, ident, art and seed planted (all but seed also clean up at the end and on exit)
#   seed     plants two entries and LEAVES them (the service restarted around it), for vm-library-check.sh roms
#            (RUY-144): a two-disc set (an m3u, two cues and their bins: five members, one entry) and a single
#            file; `clean` removes them and puts the real index back. A seed that fails cleans up itself.
#            `seed big` also plants a third nes entry of 128 members, the descriptor m000.cue and the 127 files
#            m001.bin to m127.bin, the primary m001.bin (the largest set, ADR-048 A10 point 3, in the order
#            A11 point 7 says; for vm-platform-check.sh roms, RUY-1307), and 32 covers, the most one art call
#            takes (ADR-048 A33): of the single file and of 31 more single files planted for them, each a file of
#            the art store's form ($art_dir/<id>-cover-<token>.webp, 0640, written as ruya-gamedata) with a token and
#            bytes of its own, which `seedart` names (Roms.OpenRomArt, RomsManage.OpenArt)
#            `seed chip8 <file>` plants that one file as the only entry, of the system chip8 (ROM <file>'s own bytes
#            and size in the index; vm-platform-check.sh chip8, RUY-1534), and `clean` removes it; `seed chip8 <file>
#            <file2>` plants both, two entries (vm-play-check.sh rom-tile, RUY-2110), also over a `seed chip8 <file>`
#            `seed cover <file> <picture>` is `seed chip8 <file>` with <picture> (a WebP file) as the entry's box art
#            (vm-rom-manager-check.sh art, RUY-1800); `clean` removes both
#   default-app  (RUY-1817 and RUY-1820, ADR-048 A17 and A31; not part of check: it installs vm-platform-check.sh's fixture apps and
#            sources that file for its helpers, so it needs what `vm-platform-check.sh manage` needs) ruya-platform's one
#            call at Library1 about who plays a game: as ruya-platform PlayWithCandidates answers, SetPlayWith and
#            PlayWith are AccessDenied; then the real ROM Manager, launched by Session1, asks the manager door over its
#            own connection: with no emulator of the seeded nes entry HasApp is false and DefaultApp has no name,
#            nothing chosen and installed false; with the fixture emulator HasApp and installed are true and the name is
#            the emulator's; with the player's choice stored chosen is true; an id no entry has is not-found; each HasApp
#            is what Library1's PlayWithCandidates of the entry, read as root, says. Last (RUY-1820, A31) a ROM only a port
#            plays: the chip8 test ROM and vm-play-check.sh rom-door's sample (romport) installed; HasApp of the entry is true,
#            DefaultApp of chip8 says installed false, and after the port's removal HasApp is false. That step needs
#            vm-play-check.sh next to this script and chip8, test.ch8.hex, hello-recomp-package.zip and ruya-pack as rom-door
#            does (without them it says SKIP). Everything it made is removed; the player's choice for nes is only touched when
#            the fixture is the one app that plays it
#   seedids  prints the two entries' ids, the set's first (no change on the system); `seedids big` adds the
#            third's; `seedids chip8` prints the chip8 entry's alone, `seedids chip8 two` the second's behind it
#   seedart  prints what an art call must hand out of `seed big`'s 32 covers, a line each, the single file's first:
#            <entry id>:<token>:O_RDONLY:<sha1 of its bytes> (no change on the system)
# Copy and run (vm-queue.ps1 copies every vm-*/vm_* file and lib/vm-*.sh):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-roms-check.sh scripts/vm-roms-probe.py root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-wait.sh scripts/lib/vm-artwork.sh root@127.0.0.1:/root/lib/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-roms-check.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"   # BASH_SOURCE: also right when a fixture sources this file
# wait_for (ADR-058): lib/vm-wait.sh, next to this script (vm-queue.ps1 copies it to /root/lib/).
. "$here/lib/vm-wait.sh" || { echo "FAIL: lib/vm-wait.sh must be next to this script"; exit 1; }
. "$here/lib/vm-artwork.sh" || { echo "FAIL: lib/vm-artwork.sh must be next to this script"; exit 1; }
mode="${1:-check}"
dest=org.ruyaos.GameData1
opath=/org/ruyaos/GameData1
unit=ruya-gamedata.service
gd_user=ruya-gamedata
psvc=org.ruyaos.Profiles1
ppath=/org/ruyaos/Profiles1
# Overridable for the host tests (test-vm-checks.sh).
coll="${ROMS_COLL:-/var/lib/ruyaos/roms}"
state="${ROMS_STATE:-/var/lib/ruyaos/gamedata}"
systems="${ROMS_SYSTEMS:-/usr/share/ruyaos/systems.toml}"
proc="${ROMS_PROC:-/proc}"
work="${ROMS_WORK:-/var/tmp/ruya-roms-check}"
view=/run/ruya-gamedata/ro
romstage="${ROMS_STAGE:-/var/lib/ruyaos/romstage}"
art_dir="${ROMS_ART:-/var/lib/ruyaos/romart}"
media="${ROMS_MEDIA:-/run/media/ruya-shell}"
gd_run="${ROMS_GD_RUN:-/run/ruya-gamedata}"
imp_sock="${ROMS_IMPORT_SOCK:-/run/ruya-romimport.sock}"
imp_user=ruya-romimport
# Waits (ADR-058): each ends on its event, polled once a second (wait_for), with a deadline by the clock, never a count
# of tries. A host fixture's fake that withholds an awaited event on purpose (a bug variant) writes "withheld: <the line>"
# where the check looks for the line (the journal, a monitor's output), which ends the wait at once; the check still
# finds no such line. roms_wait: a restart, a socket, a mount; imp_wait: a scan or an import job of the fixture drive
# and the drop of a held scan (the 300 polls of 1 s it had); mon_pause: what busctl monitor gets to add its match before
# the call it listens for (it prints nothing when it is ready, so this is a pause, not a wait).
roms_wait="${ROMS_WAIT:-60}"
imp_wait="${ROMS_IMPORT_WAIT:-300}"
mon_pause=1
ram_label=RUYARAMDISK   # (at most 11 characters: FAT's)
# progress: the size of its game, where scsi_debug's delay is set, and where the page cache is dropped.
progress_mib="${ROMS_PROGRESS_MIB:-400}"
scsi_debug_dir="${ROMS_SCSI_DEBUG:-/sys/bus/pseudo/drivers/scsi_debug}"
sys_dir="${ROMS_SYS:-/sys}"
drop_caches="${ROMS_DROP_CACHES:-/proc/sys/vm/drop_caches}"
ram_saved="$work/ram-saved.img"   # the volume ram_save kept
ram_loaded=0   # a mode loaded scsi_debug: ram_unplug takes it off again
stage_group=ruya-romstage
media_group=ruya-media
helpers="$work/helpers"
index="$state/index.json"
sys=nes
# The planted entries: fixed ids no import makes (32 lowercase hex, ruya_ids::valid_entry_id).
id_of() { printf 'c0ffee%026x' "$1"; }
good="$(id_of 1)"; set3="$(id_of 2)"; wr="$(id_of 3)"; own="$(id_of 4)"; guest="$(id_of 5)"
link="$(id_of 6)"; fifo="$(id_of 7)"; big="$(id_of 8)"; ghost="$(id_of 9)"
ip_good="$(id_of 17)"; ip_wr="$(id_of 18)"; ip_own="$(id_of 19)"
xd_dir="$(id_of 20)"; xd_file="$(id_of 21)"
seed_sys=chip8
seed_set="$(id_of 22)"; seed_one="$(id_of 23)"; seed_big="$(id_of 28)"; seed_c8="$(id_of 29)"; seed_c8b="$(id_of 34)"
mg_set="$(id_of 24)"; mg_one="$(id_of 25)"; mg_copy="$(id_of 98)"
# scan over the bus: the planted nes entry the stick's dup.nes is a predicted duplicate of.
sc_dup="$(id_of 30)"
# drive-access and drive-attach (drive-location: the location): the entry whose file is on the drive, and the location there.
dr_one="$(id_of 35)"; dr_place="$(id_of 36)"; dr_two="$(id_of 37)"; dr_other="$(id_of 38)"
# drive-check: a cut change's hidden folder, a link and an empty folder in a set's place.
ck_cut="$(id_of 40)"; ck_link="$(id_of 41)"; ck_empty="$(id_of 42)"
# drive-move and drive-check: $many_n small games. Their ids have a start of their own, which unplant removes.
many_ids=c0ffeecb
many_n="${ROMS_MANY:-200}"
# art: an entry with box art (its token), one without, and an id no entry has.
art_one="$(id_of 31)"; art_none="$(id_of 32)"; art_ghost="$(id_of 33)"
art_token=c0ffee01; snap_token=c0ffee03; title_token=c0ffee04
# seed big's 32 covers: "<entry id> <token> <bytes>" a line, the single file's first. The other 31 entries are planted
# for their covers alone; their ids have a start of their own, which unplant removes.
seed_cover_ids=c0ffeeca
seed_covers() {
    local n
    echo "$seed_one c0ffee02 ruya-seed-art"
    for n in $(seq 1 31); do printf '%s%024x c0ff%04x ruya-seed-art-%d\n' "$seed_cover_ids" "$n" "$n" "$n"; done
}
seed_art() {
    local id token bytes
    while read -r id token bytes; do
        echo "$id:$token:O_RDONLY:$(printf '%s' "$bytes" | sha1sum | cut -d' ' -f1)"
    done < <(seed_covers)
}
id_unknown="$(id_of 26)"; id_known="$(id_of 27)"
# ident: the kept identification table of $sys (ident.rs); how many seconds the service's identification of $sys gets
# (the helper's fetch gives up after 120 s).
table="$state/dat-$sys.table"
ident_wait="${ROMS_IDENT_WAIT:-150}"
# The folder of the entries that need a system (layout::NEEDS_SYSTEM_DIR).
needs=needs-system
# A uid of the profile range and one of the guest range (ruya_accounts::account: 1000-49999, 50000-59999).
profile_uid=1000
guest_uid=50000
fail=0
planted=0
mounted=0
# The bind mounts xdev made, unmounted (last first) before anything is removed.
bound=""
proxy_pid=""
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# prop <name> < `systemctl show -p ...` output: the value of one property
prop() { tr -d '\r' | sed -n "s/^$1=//p" | head -1; }
modes_of() { stat -c '%a %U' "$1" 2>/dev/null | tr -d '\r'; }
expect_modes() { # <path> <want>
    local got
    got="$(modes_of "$1")"
    if [ "$got" = "$2" ]; then pass "$1 is $2"; else bad "$1 is '${got:-missing}', want $2"; fi
}
# expect <label> <output> <extended regex>
expect() { if echo "$2" | grep -qE "$3"; then pass "$1"; else bad "$1: '$(echo "$2" | head -3 | tr '\n' ' ')' has no '$3'"; fi; }
# As a user without root's groups or capabilities (setpriv execs: the pid stays the command's).
as() { local u="$1"; shift; setpriv --reuid="$u" --regid="$u" --clear-groups -- "$@" 2>&1; }
call() { busctl --system call "$dest" "$opath" "$dest" "$@" 2>&1; }
probe() { python3 -I "$helpers/vm-roms-probe.py" "$@" 2>&1; }
main_pid() { systemctl show "$unit" -p MainPID | prop MainPID; }
gd_uid() { id -u "$gd_user" 2>/dev/null | tr -d '\r'; }

put_helpers() {
    install -d -m 0755 "$work" "$helpers" && install -m 0644 "$here/vm-roms-probe.py" "$helpers/"
}

answers() { call ListSystems | grep -q '"ok"'; }
# now: this moment for journalctl --since, to the microsecond: what happened earlier in the same second is not since then.
now() { date '+%Y-%m-%d %H:%M:%S.%6N'; }
# journal_says <since> <unit> <extended regex>: the unit's journal since then has a matching line (a fake's "withheld:
# <the line>" matches too: it ends a wait, and the check's verdict reads what it checks itself).
journal_says() { journalctl -u "$2" --since "$1" -o cat --no-pager 2>&1 | grep -qE "$3"; }

# restart_unit: restart the service and wait until it answers on the bus (at most $roms_wait s).
restart_unit() {
    # Six restarts in a few seconds (fd, inplace, xdev and their clean-ups) pass systemd's start limit (5 in 10 s):
    # without this the unit stays failed and every later mode finds it dead (lead-58, the 0.0.112 queue).
    systemctl reset-failed "$unit" 2>/dev/null
    systemctl restart "$unit" || return 1
    wait_for "$roms_wait" answers
}

# The view's file system type and options in the service's own mount namespace. findmnt --target prints every
# mount stacked on the path, the one underneath first; the top one is the one the service sees (RUY-1342: a drive
# mounted over the view prints the read-only view and then the drive).
view_mount() { nsenter -t "$(main_pid)" -m findmnt -n -o FSTYPE,OPTIONS --target "$view" 2>&1 | tr -d '\r' | tail -1; }

# write_index <entry spec>...: the index the planted entries need; each spec is
# <id>:<name>[,<name>...][:<system>[:<primary>[:<discs>]]] for files below $coll/<system>/<id>/ (the system $sys when none is
# given; "-" is an entry that needs a system, below $coll/needs-system/<id>/; their sha1 is read from
# <root>, the first argument, so a drive's files can be indexed before the drive is mounted). The members are
# in the order the service enforces (ADR-048 A11 point 7): one file is its own primary (0); a set lists its
# descriptor first and its <primary> is a file the descriptor names (1, the first member after it, when none is
# given; give it with the system, "<id>:<names>:$sys:2"). <discs> is the entry's disc count (RUY-1591: 1 when
# none is given; an m3u of two discs gives it after its primary, "<id>:<names>:$sys:2:2").
write_index() {
    local root="$1"; shift
    # ruya-gamedata is stopped first (its own write would replace the plant); the caller's restart_unit starts it on it.
    systemctl stop "$unit" || return 1
    python3 -I - "$root" "$sys" "$index" "$@" <<'PY'
import hashlib, json, os, sys, time
root, system, out, specs = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
entries = []
for spec in specs:
    parts = spec.split(":")
    eid, names = parts[0], parts[1]
    esys = parts[2] if len(parts) > 2 else system
    esys = "" if esys == "-" else esys
    members = []
    primary = int(parts[3]) if len(parts) > 3 else (1 if "," in names else 0)
    discs = int(parts[4]) if len(parts) > 4 else 1
    for n in names.split(","):
        p = os.path.join(root, esys or "needs-system", eid, n)
        try:
            sha = hashlib.sha1(open(p, "rb").read()).hexdigest() if os.path.isfile(p) and not os.path.islink(p) else "0" * 40
        except OSError:
            sha = "0" * 40
        size = os.path.getsize(p) if os.path.isfile(p) and not os.path.islink(p) else 16
        members.append({"name": n, "size": size, "sha1": sha})
    # Every index entry has its import time, `added` (RUY-1366: an entry without it makes the index unusable),
    # and its disc count, `discs` (RUY-1591: an entry without it is left out).
    entries.append({"id": eid, "system": esys, "title": "check " + eid[-2:], "added": int(time.time()), "primary": primary, "discs": discs, "members": members})
with open(out, "w", encoding="utf-8") as f:
    json.dump({"version": 1, "entries": entries}, f)
PY
}

# entry <root> <id>: an entry folder; file <root> <id> <name> [<mode> <owner>]: a member of 16 bytes.
private_dir() { mkdir -p "$1" && chmod 0700 "$1"; }
entry() { private_dir "$1/${3:-$sys}/$2" && chown "$gd_user:$gd_user" "$1/${3:-$sys}" "$1/${3:-$sys}/$2"; }
file() {
    head -c 16 /dev/urandom > "$1/$sys/$2/$3"
    chown "${5:-$gd_user}:${5:-$gd_user}" "$1/$sys/$2/$3"; chmod "${4:-0644}" "$1/$sys/$2/$3"
}

# The real index is kept in $work/index-backup (index.json, or `none` when there was none), with pending.json, until
# unplant puts it back; a backup left by an earlier run that died is restored, never overwritten.
index_backup="$work/index-backup"
# index_kept: the backup is whole, so an index can be planted, and a pending.json in $state is not the machine's own.
index_kept() { [ -f "$index_backup/index.json" ] || [ -f "$index_backup/none" ]; }
# move_plan <from> <to>: a pending.json that is there, never over another one.
move_plan() { [ ! -e "$1/pending.json" ] || { [ ! -e "$2/pending.json" ] && mv "$1/pending.json" "$2/pending.json"; }; }
backup_index() {
    planted=1
    index_kept && return
    # The service is stopped before anything: a plan or an index it wrote in between would not be in the backup. The
    # caller's restart_unit starts it.
    # Its plan (what a change left to do) goes first: carried out by a planted index it would remove real games. What
    # makes the backup whole comes last, at once.
    systemctl stop "$unit" && private_dir "$index_backup" && move_plan "$state" "$index_backup" \
        && if [ -f "$index" ]; then cp -p "$index" "$index_backup/index.new" && mv "$index_backup/index.new" "$index_backup/index.json"
        else : > "$index_backup/none"; fi \
        || { echo "FAIL: cannot keep $index and $state/pending.json in $index_backup: nothing is planted"; exit 1; }
}
# restore_index: the reverse, for a backup that is not whole too; cut short anywhere it can be done again. When it fails
# the backup stays.
restore_index() {
    [ -d "$index_backup" ] || return 0
    if index_kept; then
        if [ -f "$index_backup/index.json" ]; then cp -p "$index_backup/index.json" "$index"; else rm -f "$index"; fi \
            && rm -f "$state/pending.json" && rm -f "$index_backup/index.json" "$index_backup/none"
    fi && move_plan "$index_backup" "$state" && rm -rf "$index_backup" \
        || { echo "FAIL: the machine's own index or plan is not back: it is in $index_backup"; return 1; }
}

# Puts the index and the collection back as they were and restarts the service, then the artwork setting a mode kept.
unplant() {
    local id
    [ -n "$proxy_pid" ] && kill "$proxy_pid" 2>/dev/null; proxy_pid=""
    # The mount over the collection first: drive-access's is the disk's own.
    if [ "$mounted" = 1 ]; then umount "$coll" && mounted=0; fi
    ram_unplug || fail=1
    rm -f "$ram_saved"
    for id in $bound; do umount "$id" || echo "WARN: cannot unmount $id"; done
    bound=""
    [ "$planted" = 1 ] || { artwork_restore || fail=1; return 0; }
    # Stopped while the real index is put back, as for a plant (write_index).
    systemctl stop "$unit"
    for id in "$good" "$set3" "$wr" "$own" "$guest" "$link" "$fifo" "$big" "$ip_good" "$ip_wr" "$ip_own" "$xd_dir" "$xd_file" "$seed_set" "$seed_one" "$seed_big" "$mg_set" "$mg_one" "$mg_copy" "$id_unknown" "$id_known" "$sc_dup" "$dr_one" "$dr_two" "$dr_other" "$art_one" "$art_none"; do
        rm -rf "${coll:?}/$sys/$id" "${coll:?}/$sys/.$id" "${coll:?}/$needs/$id"
    done
    rm -rf "${coll:?}/$sys/$seed_cover_ids"* "${art_dir:?}/$seed_cover_ids"* "${coll:?}/$sys/$many_ids"* "${coll:?}/$sys/.$many_ids"*
    # art: the planted file and its temp name (ruya_ids::art_temp_name), when DeleteArtwork did not remove them.
    rm -f "${art_dir:?}/$art_one-"* "${art_dir:?}/$seed_one-"* "${art_dir:?}/$seed_c8-"*
    rm -rf "${coll:?}/$seed_sys/$seed_c8" "${coll:?}/$seed_sys/$seed_c8b"
    rmdir "$coll/$sys" "$coll/$needs" "$coll/$seed_sys" 2>/dev/null
    restore_index || fail=1
    # ident: the table as it was (the one it fetched goes).
    if [ -d "$work/ident-backup" ]; then
        rm -f "$table"
        [ -f "$work/ident-backup/dat-$sys.table" ] && mv "$work/ident-backup/dat-$sys.table" "$table"
        rm -rf "$work/ident-backup"
    fi
    planted=0
    # A check must never report green while it leaves the service dead for the next one.
    restart_unit >/dev/null 2>&1 || { artwork_restore; echo "FAIL: $unit did not come back after the clean-up"; exit 1; }
    artwork_restore || fail=1
}
trap unplant EXIT

check_service() {
    local pid uid uids c v ifs out n
    echo "--- service: the unit, its user, capabilities, network and modes"
    if [ "$(systemctl is-active "$unit" 2>&1 | tr -d '\r')" = active ]; then pass "$unit is active"; else bad "$unit is not active"; return; fi
    pid="$(main_pid)"
    uid="$(gd_uid)"
    [ -n "$uid" ] || { bad "there is no user $gd_user"; return; }
    uids="$(awk '$1 == "Uid:" {print $2, $3, $4, $5}' "$proc/$pid/status" 2>/dev/null)"
    if [ "$uids" = "$uid $uid $uid $uid" ]; then pass "the service runs as $gd_user (every uid $uid)"; else bad "the service's uids are '$uids', want $gd_user's $uid"; fi
    for c in CapEff CapPrm CapBnd CapAmb; do
        v="$(awk -v k="$c:" '$1 == k {print $2}' "$proc/$pid/status" 2>/dev/null)"
        if [ "$v" = 0000000000000000 ]; then pass "its $c is 0"; else bad "its $c is '$v', want 0000000000000000"; fi
    done
    ifs="$(awk -F: 'NR > 2 {gsub(/ /, "", $1); printf "%s ", $1}' "$proc/$pid/net/dev" 2>/dev/null)"
    if [ "$ifs" = "lo " ]; then pass "no network: its namespace has lo only"; else bad "its network interfaces are '$ifs', want lo only"; fi
    out="$(as "$gd_user" ls "$proc/$pid/root/")"
    case "$out" in *"Permission denied"*) pass "it is not dumpable: its own uid cannot open /proc/$pid/root" ;;
        *) bad "its own uid lists /proc/$pid/root: '$(echo "$out" | head -2 | tr '\n' ' ')' (not dumpable?)" ;; esac
    expect_modes "$coll" "700 $gd_user"
    expect_modes "$state" "700 $gd_user"
    expect_modes "$systems" "644 root"
    out="$(view_mount)"
    case " $out" in *" ro"|*" ro,"*) pass "the view $view is read-only in its namespace ($out)" ;;
        *) bad "the view $view in its namespace is '$out', want a read-only mount" ;; esac
    out="$(call ListSystems)"
    n="$(echo "$out" | awk '{print $3}')"
    if echo "$out" | grep -q '^sa(sss) "ok" ' && [ "${n:-0}" -ge 10 ] 2>/dev/null; then pass "ListSystems answers ok with $n systems"
    else bad "ListSystems: '$(echo "$out" | cut -c1-120)'"; fi
    echo "    $(systemd-analyze security "$unit" --no-pager 2>&1 | grep -i 'overall exposure' | tr -d '\r')"
}

signed_in_user() {
    local p
    p="$(busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile 2>/dev/null | tr -d '\r' | sed -n 's/^s "\(.*\)"$/\1/p')"
    [ -n "$p" ] && echo "ruya-$p"
}

# proxy_up_or_gone <socket>: the proxy listens on its socket, or it has exited (it never will).
proxy_up_or_gone() { [ -S "$1" ] || ! kill -0 "$proxy_pid" 2>/dev/null; }
check_policy() {
    local out user sock
    echo "--- policy: who may call GameData1"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    expect "root may call ListSystems" "$(call ListSystems)" '^sa\(sss\) "ok"'
    expect "ruya-shell may call ListSystems" "$(as ruya-shell busctl --system call "$dest" "$opath" "$dest" ListSystems)" '^sa\(sss\) "ok"'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ListEntries 'a{sv}uu' 0 0 1)"
    expect "ruya-platform may call ListEntries (its allow-list)" "$out" '^saa\{sv\} "ok"'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" OpenEntry ss not-an-id "")"
    expect "ruya-platform may call OpenEntry (the service answers it)" "$out" '^sa\(sh\) "invalid-argument"'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" SetHeld sas "" 0)"
    expect "ruya-platform may call SetHeld (no holder is refused)" "$out" '^s "invalid-argument"$'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ListSystems)"
    expect "ruya-platform may not call ListSystems (not on its list)" "$out" 'Access denied|AccessDenied'
    expect "ruya-shell may call CountEntries (an empty filter)" "$(as ruya-shell busctl --system call "$dest" "$opath" "$dest" CountEntries 'a{sv}' 0)" '^sut "ok" [0-9]+ [0-9]+$'

    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" CountEntries 'a{sv}' 0)"
    expect "ruya-platform may not call CountEntries (the shell's)" "$out" 'Access denied|AccessDenied'

    # RUY-1677: the manager door's jobs and drive (its method_callers); CancelJob with no profile changes nothing.
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ListJobs)"
    expect "ruya-platform may call ListJobs (its allow-list)" "$out" '^sa\(sa\{sv\}\) "ok"'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" CancelJob ssb job-0 "" false)"
    expect "ruya-platform may call CancelJob (no profile: refused by the service)" "$out" '^s "(not-allowed|not-found)"$'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ImportAvailable)"
    expect "ruya-platform may call ImportAvailable (its allow-list)" "$out" '^sb "ok" (true|false)$'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" Import 'ssa{sv}' vol p1 0)"
    expect "ruya-platform may not call Import (the shell's)" "$out" 'Access denied|AccessDenied'
    out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" Delete as 1 "$(id_of 99)")"
    expect "ruya-platform may not call Delete (the shell's)" "$out" 'Access denied|AccessDenied'
    # RUY-144: ruya-library reads the collection for Library1 with ListEntries, and nothing else.
    out="$(as ruya-library busctl --system call "$dest" "$opath" "$dest" ListEntries 'a{sv}uu' 0 0 1)"
    expect "ruya-library may call ListEntries (its allow-list)" "$out" '^saa\{sv\} "ok"'
    out="$(as ruya-library busctl --system call "$dest" "$opath" "$dest" CountEntries 'a{sv}' 0)"
    expect "ruya-library may not call CountEntries (the shell's)" "$out" 'Access denied|AccessDenied'

    out="$(as ruya-library busctl --system call "$dest" "$opath" "$dest" OpenEntry ss not-an-id "")"
    expect "ruya-library may not call OpenEntry (no ROM fd reaches it)" "$out" 'Access denied|AccessDenied'
    out="$(as ruya-library busctl --system call "$dest" "$opath" "$dest" ListSystems)"
    expect "ruya-library may not call ListSystems (not on its list)" "$out" 'Access denied|AccessDenied'
    user="$(signed_in_user)"
    if [ -n "$user" ]; then
        expect "$user (a profile user) may not call GameData1" "$(as "$user" busctl --system call "$dest" "$opath" "$dest" ListSystems)" 'Access denied|AccessDenied'
    else
        bad "nobody is signed in (sign a profile in first): the profile user's refusal is not checked"
    fi
    # A sandbox's system bus: xdg-dbus-proxy with the filter Flatpak gives an app whose one bus permission
    # is --system-talk-name=org.ruyaos.Platform1 (the ROM door's users).
    sock="$work/proxy/bus"
    private_dir "$work/proxy" && chown nobody "$work/proxy"
    rm -f "$sock"
    setpriv --reuid=nobody --regid=nobody --clear-groups -- xdg-dbus-proxy unix:path=/run/dbus/system_bus_socket "$sock" --filter --talk=org.ruyaos.Platform1 &
    proxy_pid=$!
    wait_for "$roms_wait" proxy_up_or_gone "$sock"
    out="$(as nobody python3 -I "$helpers/vm-roms-probe.py" gd-call "$sock" ListSystems)"
    expect "a sandbox cannot reach GameData1 (the proxy's filter)" "$out" '^CALL org\.freedesktop\.DBus\.Error\.(ServiceUnknown|NameHasNoOwner)'
    kill "$proxy_pid" 2>/dev/null; proxy_pid=""
}

# The status line of a probe run; the journal since $since.
status_of() { echo "$1" | grep '^OPEN' | head -1; }
journal_since() { journalctl -u "$unit" --since "$since" -o cat --no-pager 2>&1 | tr -d '\r'; }
# The OpenEntry lines of one entry: `expect` shows the first three lines of what it is given when it fails, and the
# journal since the restart starts with systemd's Stopping lines (RUY-1342: they hid the errno of a refused open).
open_journal() { journal_since | grep -a "OpenEntry $1"; }

check_fd() {
    local out i names j
    echo "--- fd: what OpenEntry hands out, and what it refuses"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    backup_index
    for i in "$good" "$set3" "$wr" "$own" "$guest" "$link" "$fifo" "$big"; do entry "$coll" "$i" || { bad "cannot make $coll/$sys/$i"; return; }; done
    file "$coll" "$good" good.nes
    file "$coll" "$set3" disc.cue; file "$coll" "$set3" track01.bin; file "$coll" "$set3" track02.bin
    file "$coll" "$wr" wr.nes 0666
    file "$coll" "$own" own.nes 0644 "$profile_uid"
    file "$coll" "$guest" guest.nes 0644 "$guest_uid"
    file "$coll" "$good" target.nes
    ln -s ../"$good"/target.nes "$coll/$sys/$link/link.nes"
    mkfifo -m 0644 "$coll/$sys/$fifo/fifo.nes" && chown "$gd_user:$gd_user" "$coll/$sys/$fifo/fifo.nes"
    names=""; for j in $(seq 1 129); do file "$coll" "$big" "m$j.bin"; names="$names${names:+,}m$j.bin"; done
    write_index "$coll" "$good:good.nes" "$set3:disc.cue,track01.bin,track02.bin" "$wr:wr.nes" "$own:own.nes" \
        "$guest:guest.nes" "$link:link.nes" "$fifo:fifo.nes" "$big:$names" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    since="$(now)"
    restart_unit || { bad "$unit did not answer after the restart with the planted index"; return; }
    expect "the entry of 129 members is left out of the index" "$(journal_since)" "left out .*$big.*129 members, not 1 to 128"
    out="$(probe gd-open "$good" nobody)"; echo "$out" | sed 's/^/    /'
    expect "a good member: ok, one fd" "$out" '^OPEN status=ok members=1 fds=1 names=good.nes$'
    expect "its fd is O_RDONLY" "$out" '^FD good.nes flags=O_RDONLY mode=0644'
    expect "it reopens read-only" "$out" '^REOPEN good.nes as root O_RDONLY: ok'
    expect "root cannot reopen it for writing: EROFS, the fd carries the read-only view" "$out" '^REOPEN good.nes as root O_RDWR: EROFS'
    expect "nor append to it (EROFS)" "$out" '^REOPEN good.nes as root O_WRONLY\|O_APPEND: EROFS'
    expect "nobody cannot reopen it for writing" "$out" '^REOPEN good.nes as nobody O_RDWR: (EROFS|EACCES)'
    out="$(probe gd-open "$set3")"
    expect "a set of three: three fds in the index's order" "$out" '^OPEN status=ok members=3 fds=3 names=disc.cue,track01.bin,track02.bin$'
    for i in "$wr:wr.nes:group- or other-writable" "$own:own.nes:owned by uid $profile_uid, a uid an app can run as" \
        "$guest:guest.nes:owned by uid $guest_uid, a uid an app can run as" "$link:link.nes:a link on its path; links are not followed" "$fifo:fifo.nes:not a regular file \(Fifo\)"; do
        out="$(probe gd-open "${i%%:*}")"
        j="${i#*:}"
        expect "${j%%:*} is refused: failed, nothing handed out" "$out" '^OPEN status=failed members=0 fds=0'
        expect "the journal says why ${j%%:*} stayed: ${j#*:}" "$(open_journal "${i%%:*}")" "OpenEntry ${i%%:*}: no fd handed out: $sys/${i%%:*}/${j%%:*}: .*${j#*:}"
    done
    expect "the left-out entry is not found" "$(probe gd-open "$big")" '^OPEN status=not-found'
    expect "an id no entry has is not found" "$(probe gd-open "$ghost")" '^OPEN status=not-found'
    expect "an id that is not one is invalid" "$(probe gd-open "../$good")" '^OPEN status=invalid-argument'
    unplant
}

check_inplace() {
    local out uid opts drive
    echo "--- inplace: a drive mounted after the service started"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    uid="$(gd_uid)"
    [ -n "$uid" ] || { bad "there is no user $gd_user"; return; }
    # The drive's files, staged first so the index can name them before the drive is there.
    drive="$work/drive"
    rm -rf "$drive"; private_dir "$drive"
    entry "$drive" "$ip_good"; entry "$drive" "$ip_wr"; entry "$drive" "$ip_own"
    file "$drive" "$ip_good" good.nes
    file "$drive" "$ip_wr" wr.nes 0666
    file "$drive" "$ip_own" own.nes 0644 "$profile_uid"
    backup_index
    write_index "$drive" "$ip_good:good.nes" "$ip_wr:wr.nes" "$ip_own:own.nes" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    mount -t tmpfs -o "mode=0700,uid=$uid,gid=$uid,size=16m" ruya-roms-drive "$coll" || { bad "cannot mount the test drive on $coll"; return; }
    mounted=1
    cp -a "$drive/$sys" "$coll/" || { bad "cannot copy the files onto the drive"; return; }
    opts="$(view_mount)"
    case "$opts" in
    tmpfs\ rw*) pass "the drive reached the service's view read-write ($opts): the fd rule is the guard" ;;
    *) bad "the drive mounted after the start is not the service's view read-write ('$opts'); A10 point 2's premise does not hold here"; return ;;
    esac
    expect "a 0666 file on the drive is refused" "$(probe gd-open "$ip_wr")" '^OPEN status=failed members=0 fds=0'
    expect "a file a profile uid owns on the drive is refused" "$(probe gd-open "$ip_own")" '^OPEN status=failed members=0 fds=0'
    out="$(probe gd-open "$ip_good" nobody)"; echo "$out" | grep -E '^(OPEN|FD|REOPEN)' | sed 's/^/    /'
    expect "a good file on the drive: ok, one fd" "$out" '^OPEN status=ok members=1 fds=1'
    expect "its fd does not reopen for writing as nobody" "$out" '^REOPEN good.nes as nobody O_RDWR: EACCES'
    unplant
}

check_xdev() {
    local outside
    echo "--- xdev: a mount below the collection is never crossed"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    # Outside roms/ but on the same file system as the collection (a bind keeps st_dev; the mount id differs).
    outside="$work/outside"
    rm -rf "$outside"; private_dir "$outside" && chown "$gd_user:$gd_user" "$outside"
    head -c 16 /dev/urandom > "$outside/x.nes"; chown "$gd_user:$gd_user" "$outside/x.nes"; chmod 0644 "$outside/x.nes"
    head -c 16 /dev/urandom > "$outside/y.nes"; chown "$gd_user:$gd_user" "$outside/y.nes"; chmod 0644 "$outside/y.nes"
    backup_index
    entry "$coll" "$xd_dir" && entry "$coll" "$xd_file" || { bad "cannot make the entries"; return; }
    file "$coll" "$xd_file" y.nes
    write_index "$coll" "$xd_dir:x.nes" "$xd_file:y.nes" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    since="$(now)"
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    # After the start, as a drive would come: the binds propagate into the service's view.
    mount --bind "$outside" "$coll/$sys/$xd_dir" || { bad "cannot bind $outside onto $coll/$sys/$xd_dir"; return; }
    bound="$coll/$sys/$xd_dir $bound"
    mount --bind "$outside/y.nes" "$coll/$sys/$xd_file/y.nes" || { bad "cannot bind a file over $coll/$sys/$xd_file/y.nes"; return; }
    bound="$coll/$sys/$xd_file/y.nes $bound"
    expect "a folder bound onto an entry is refused: failed, nothing handed out" "$(probe gd-open "$xd_dir")" '^OPEN status=failed members=0 fds=0'
    expect "the journal names the other mount: the entry folder" "$(open_journal "$xd_dir")" \
        "OpenEntry $xd_dir: no fd handed out: $sys/$xd_dir/x.nes: $sys/$xd_dir is on another mount \(mount id [0-9]+, the folder's is [0-9]+\)"
    expect "a file bound over a member is refused: failed, nothing handed out" "$(probe gd-open "$xd_file")" '^OPEN status=failed members=0 fds=0'
    expect "the journal names the other mount: the member" "$(open_journal "$xd_file")" \
        "OpenEntry $xd_file: no fd handed out: $sys/$xd_file/y.nes: $sys/$xd_file/y.nes is on another mount \(mount id [0-9]+, the folder's is [0-9]+\)"
    unplant
    rm -rf "$outside"
}

# The 128 member names of the big seed, in its order, comma-separated: the descriptor m000.cue, then the 127 files
# m001.bin to m127.bin (the first the primary, index 1); that order is also the names' sorted order.
big_members() { local n; printf 'm000.cue'; for n in $(seq 1 127); do printf ',m%03d.bin' "$n"; done; }
# seed [big]: a two-disc set and a single file, left in the collection for vm-library-check.sh roms (RUY-144);
# with big also the set of 128 and 32 covers (vm-platform-check.sh roms and manage, RUY-1307, RUY-2140).
seed() {
    local m specs=() want=2 word=two id token bytes roms=() arts=()
    [ "${1:-}" = chip8 ] && { seed_chip8 "${@:2}"; return; }
    [ "${1:-}" = cover ] && { seed_cover "${2:-}" "${3:-}"; return; }
    echo "--- seed: a two-disc set and a single file${1:+ and a set of 128}, left for Library1 and the ROM door"
    backup_index
    entry "$coll" "$seed_set" && entry "$coll" "$seed_one" || { bad "cannot make the entries"; return; }
    for m in set.m3u d1.cue d1.bin d2.cue d2.bin; do file "$coll" "$seed_set" "$m"; done
    file "$coll" "$seed_one" one.nes
    # The set's primary is the first disc's primary, d1.bin (index 2), and its discs 2: what the import helper sets.
    specs=("$seed_set:set.m3u,d1.cue,d1.bin,d2.cue,d2.bin:$sys:2:2" "$seed_one:one.nes")
    if [ "${1:-}" = big ]; then
        entry "$coll" "$seed_big" || { bad "cannot make the entry of 128"; return; }
        for m in $(big_members | tr ',' ' '); do file "$coll" "$seed_big" "$m"; done
        specs+=("$seed_big:$(big_members)"); want=34; word="34 (31 of them for their covers)"
        # The covers' entries (the first is the single file above), one chown for all of them.
        while read -r id token bytes; do
            arts+=("$art_dir/$id-cover-$token.webp" "$bytes")
            [ "$id" = "$seed_one" ] && continue
            mkdir -p "$coll/$sys/$id" && echo "$id" > "$coll/$sys/$id/cover.nes"
            roms+=("$coll/$sys/$id"); specs+=("$id:cover.nes")
        done < <(seed_covers)
        chown -R "$gd_user:$gd_user" "${roms[@]}" && chmod 0700 "${roms[@]}" && chmod 0644 "${roms[@]/%//cover.nes}" \
            || { bad "cannot make the covers' entries"; return; }
        # The covers, written as the art store writes (check_art); the restart below reads their tokens.
        as "$gd_user" sh -c 'umask 077; while [ $# -gt 0 ]; do printf %s "$2" > "$1" && chmod 0640 "$1" || exit 1; shift 2; done' \
            sh "${arts[@]}" >/dev/null || { bad "ruya-gamedata cannot write the covers in $art_dir"; return; }
    fi
    write_index "$coll" "${specs[@]}" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    expect "the seeded entries are listed: $word, the set once" "$(call ListEntries 'a{sv}uu' 0 0 100)" "^saa\{sv\} \"ok\" $want( |\$)"
    # Left for the library check: `clean` (or a failed seed, through the exit trap) removes them.
    [ "$fail" = 0 ] && planted=0
}

# seed chip8 <file>: <file> as the one entry of the system chip8 (RUY-1534: the sample's ROM, which is not nes), left in
# the collection like the seed above; its size and sha1 in the index are the file's.
seed_chip8() {
    local rom id name=test.ch8 specs=() ids=("$seed_c8" "$seed_c8b") what="the chip8 entry is listed"
    set -- "$1" ${2:+"$2"}
    echo "--- seed: $* as the only chip8 entries, left for the ROM door"
    [ "$#" = 2 ] && what="the two chip8 entries are listed"
    backup_index
    for rom in "$@"; do
        id="${ids[${#specs[@]}]}"
        [ -f "$rom" ] || { bad "no ROM at '$rom'"; return; }
        entry "$coll" "$id" "$seed_sys" || { bad "cannot make the entry"; return; }
        cp "$rom" "$coll/$seed_sys/$id/$name" || { bad "cannot plant $rom"; return; }
        chown "$gd_user:$gd_user" "$coll/$seed_sys/$id/$name"; chmod 0644 "$coll/$seed_sys/$id/$name"
        specs+=("$id:$name:$seed_sys")
    done
    write_index "$coll" "${specs[@]}" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    expect "$what" "$(call ListEntries 'a{sv}uu' 0 0 10)" "^saa\{sv\} \"ok\" ${#specs[@]}( |\$)"
    [ "$fail" = 0 ] && planted=0
}

# seed cover <file> <picture>: seed chip8 <file> with <picture> as the entry's box art, written as the art store writes it
# (check_art) before the restart that reads the tokens.
seed_cover() {
    local f="$art_dir/$seed_c8-cover-$art_token.webp"
    [ -f "$2" ] || { bad "no picture at '$2'"; return; }
    backup_index
    as "$gd_user" sh -c "umask 077; cat > '$f' && chmod 0640 '$f'" < "$2" || { bad "ruya-gamedata cannot write $f"; return; }
    seed_chip8 "$1"
    expect "the entry has the cover's token as art" "$(call ListEntries 'a{sv}uu' 1 ids as 1 "$seed_c8" 0 10)" "\"art\" s \"$art_token\""
    [ "$fail" = 0 ] || planted=1
}

# manage: who may call the manager's members, then SetSystem, FixMatch and Delete on a planted collection (RUY-1399, RUY-1872).
# platform_denied "<member> <signature> <arguments>"...: each call as ruya-platform is AccessDenied (members GameData1.xml
# marks org.ruyaos.Caller "shell": never ruya-platform's, lint-bus-policies rule 7).
platform_denied() {
    local m out
    for m in "$@"; do
        # shellcheck disable=SC2086 # the member and its arguments, split on purpose
        out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" $m)"
        expect "ruya-platform may not call ${m%% *} (the shell's)" "$out" 'Access denied|AccessDenied'
    done
}
# The import preview's members (RUY-1745), as platform_denied takes them.
scan_members=("Scan s vol" "ScanResult s scan-1" "CancelScan s scan-1")

check_manage() {
    local out m ghost
    echo "--- manage: the ROM Manager's members (ADR-048 A12.2)"
    ghost="$(id_of 99)"
    # The shell's members: never ruya-platform's; the shell's calls reach the service.
    platform_denied "CountEntries a{sv} 0" "Delete as 1 $ghost" "Move a{sv}ssa{sv} 0 nowhere p1 0" "CountMove a{sv}s 0 internal" \
        LocationDrives "AddLocation ssa{sv} vol p1 0" "RemoveLocation sa{sv} $ghost 0" "Import ssa{sv} vol p1 0" \
        "${scan_members[@]}" "JobProblems s job-1"
    expect "ruya-shell may call Delete (an id no entry has: ok, none removed)" \
        "$(as ruya-shell busctl --system call "$dest" "$opath" "$dest" Delete as 1 "$ghost")" '^sas "ok" 0$'
    # No location has that form: with a real one an empty filter would move the player's games.
    expect "ruya-shell may call Move (no such form of a location)" "$(shell_call Move 'a{sv}ssa{sv}' 0 nowhere p1 0)" '^ss "invalid-argument" ""$'
    expect "ruya-shell may call CountMove (no such form of a location)" "$(shell_call CountMove 'a{sv}s' 0 nowhere)" '^suttuus "invalid-argument" 0 0 0 0 0 ""$'
    expect "ruya-shell may call LocationDrives" "$(shell_call LocationDrives)" '^saa\{sv\} "ok"'
    expect "ruya-shell may call AddLocation (no such volume)" "$(shell_call AddLocation 'ssa{sv}' vol p1 0)" '^sss "not-found" "" ""$'
    expect "ruya-shell may call RemoveLocation (no such location)" "$(shell_call RemoveLocation 'sa{sv}' "$ghost" 0)" '^s "not-found"$'
    # ruya-platform's forwarded members (its method_callers): each answers.
    expect "ruya-platform may call ManageList" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ManageList 'a{sv}uu' 0 0 1)" '^saa\{sv\} "ok"'
    expect "ruya-platform may call ManageSystems" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ManageSystems)" '^sa\(ssut\) "ok"'
    expect "ruya-platform may call Candidates (an id no entry has)" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" Candidates ss "$ghost" '')" '^saa\{sv\} "not-found"'
    expect "ruya-platform may call GetSettings" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" GetSettings)" '^sa\{sv\} "ok"'
    expect "ruya-platform may call SetSetting (an unknown key: nothing written)" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" SetSetting sv check-key b false)" '^s "invalid-argument"$'
    expect "ruya-platform may call ListLocations" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ListLocations)" '^saa\{sv\} "ok"'
    expect "ruya-platform may call FixMatch (an id no entry has)" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" FixMatch 'sa{sv}' "$ghost" 1 title s Check)" '^s "not-found"$'
    expect "ruya-platform may call SetSystem (an id no entry has)" "$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" SetSystem ass 1 "$ghost" "$sys")" '^saa\{sv\} "ok" 1 .*"reason" s "not-found"'
    # A test collection: a cue set that needs a system, a nes file and a copy of it that needs a system.
    backup_index
    { private_dir "$coll/$needs/$mg_set" && private_dir "$coll/$needs/$mg_copy" \
        && chown "$gd_user:$gd_user" "$coll/$needs" "$coll/$needs/$mg_set" "$coll/$needs/$mg_copy" && entry "$coll" "$mg_one"; } \
        || { bad "cannot make the manage entries"; return; }
    for m in set.cue set.bin; do
        head -c 16 /dev/urandom > "$coll/$needs/$mg_set/$m"; chown "$gd_user:$gd_user" "$coll/$needs/$mg_set/$m"; chmod 0644 "$coll/$needs/$mg_set/$m"
    done
    file "$coll" "$mg_one" one.nes
    cp -p "$coll/$sys/$mg_one/one.nes" "$coll/$needs/$mg_copy/copy.bin" || { bad "cannot copy the nes file"; return; }
    write_index "$coll" "$mg_set:set.cue,set.bin:-" "$mg_one:one.nes" "$mg_copy:copy.bin:-" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    # ListLocations counts the games and the entries that need a system apart (A20 point 8, RUY-1907): one game and two others are planted.
    out="$(call ListLocations)"
    expect "ListLocations counts the one game (entries)" "$out" '"entries" u 1( |$)'
    expect "and the two entries that need a system apart (needs_system)" "$out" '"needs_system" u 2( |$)'
    # One call: the set is filed, the others are kept in the order asked (a record's keys come in any order).
    out="$(call SetSystem ass 3 "$ghost" "$mg_copy" "$mg_set" "$sys")"
    expect "SetSystem files the set under $sys and keeps the two others, in order" "$out" "^saa\{sv\} \"ok\" 2 .*\"id\" s \"$ghost\".*\"id\" s \"$mg_copy\""
    expect "an id no entry has is kept as not-found" "$out" '"reason" s "not-found"'
    expect "the copy is kept as a duplicate" "$out" '"reason" s "duplicate"'
    expect "and its twin is the file $sys has" "$out" "\"twin\" s \"$mg_one\""
    if [ -f "$coll/$needs/$mg_copy/copy.bin" ]; then pass "the copy's folder stayed in $needs/"; else bad "the copy's folder left $needs/"; fi
    if [ -f "$coll/$sys/$mg_set/set.cue" ] && [ -f "$coll/$sys/$mg_set/set.bin" ] && [ ! -e "$coll/$needs/$mg_set" ]; then
        pass "the set's folder moved whole to $sys/"
    else bad "the set's folder did not move whole: $(ls "$coll/$sys/$mg_set" "$coll/$needs/$mg_set" 2>&1 | tr '\n' ' ')"; fi
    expect "FixMatch retitles the file" "$(call FixMatch 'sa{sv}' "$mg_one" 1 title s 'Checked title')" '^s "ok"$'
    out="$(python3 -I -c 'import json, sys; d = {e["id"]: e for e in json.load(open(sys.argv[1]))["entries"]}; print(d[sys.argv[2]]["system"], d[sys.argv[3]]["title"])' "$index" "$mg_set" "$mg_one" 2>&1)"
    expect "the index files the set under $sys and holds the new title" "$out" "^$sys Checked title$"
    expect "Delete answers the three ids" "$(call Delete as 3 "$mg_set" "$mg_one" "$mg_copy")" "^sas \"ok\" 3 \"$mg_set\" \"$mg_one\" \"$mg_copy\"$"
    if [ ! -e "$coll/$sys/$mg_set" ] && [ ! -e "$coll/$sys/$mg_one" ] && [ ! -e "$coll/$needs/$mg_copy" ]; then pass "their folders are gone"
    else bad "a deleted entry's folder is left: $(ls "$coll/$sys" "$coll/$needs" 2>&1 | tr '\n' ' ')"; fi
    out="$(python3 -I -c 'import json, sys; print(len([e for e in json.load(open(sys.argv[1]))["entries"] if e["id"] in sys.argv[2:]]))' "$index" "$mg_set" "$mg_one" "$mg_copy" 2>&1)"
    expect "the index no longer names them" "$out" '^0$'
    unplant
}

# check_art: the box art folder, its files, OpenArt and DeleteArtwork (ADR-048 A14, RUY-1796).
check_art() {
    local out managed f user=ruya-platform
    echo "--- art: the box art folder and OpenArt (ADR-048 A14)"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    out="$(stat -c '%a %U %G' "$art_dir" 2>&1 | tr -d '\r')"
    if [ "$out" = "2750 $gd_user ruya-shell" ]; then pass "$art_dir is 2750 $gd_user:ruya-shell"; else bad "$art_dir is '$out', want 2750 $gd_user ruya-shell"; return; fi
    # Artwork off until unplant: a fetch would put covers back into the folder DeleteArtwork empties.
    artwork_keep || { bad "cannot read the artwork setting"; return; }
    expect "SetSetting turns artwork off" "$(call SetSetting sv artwork b false)" '^s "ok"$'
    backup_index
    { entry "$coll" "$art_one" && entry "$coll" "$art_none"; } || { bad "cannot make the art entries"; return; }
    file "$coll" "$art_one" one.nes; file "$coll" "$art_none" none.nes
    write_index "$coll" "$art_one:one.nes" "$art_none:none.nes" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    # The store's write (art.rs: created under the unit's UMask 0077, then fchmod 0640), as the cover fetch stores (RUY-1797); the planted entries are unidentified, so none is fetched.
    f="$art_dir/$art_one-cover-$art_token.webp"
    as "$gd_user" sh -c "umask 077; printf ruya-check-art > '$f' && chmod 0640 '$f'" || { bad "ruya-gamedata cannot write $f"; return; }
    out="$(stat -c '%a %U %G' "$f" 2>&1 | tr -d '\r')"
    if [ "$out" = "640 $gd_user ruya-shell" ]; then pass "an art file is 640 $gd_user:ruya-shell (the folder's setgid gives the group)"; else bad "the art file is '$out', want 640 $gd_user ruya-shell"; fi
    expect "ruya-shell opens the art file" "$(as ruya-shell python3 -I "$helpers/vm-roms-probe.py" media-open "$art_dir" "${f##*/}" | tr -d '\r')" '^OPEN ok ruya-check-art$'
    expect "a profile uid cannot open it (EACCES)" "$(as "$profile_uid" python3 -I "$helpers/vm-roms-probe.py" media-open "$art_dir" "${f##*/}" | tr -d '\r')" '^OPEN EACCES$'
    # The pictures behind the two (ADR-048 A35 point 11): a snap beside the cover, a title picture alone.
    as "$gd_user" sh -c 'umask 077; for f; do printf behind > "$f" && chmod 0640 "$f" || exit 1; done' sh \
        "$art_dir/$art_one-snap-$snap_token.webp" "$art_dir/$art_none-title-$title_token.webp" \
        || { bad "ruya-gamedata cannot write the pictures behind"; return; }
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    out="$(call ListEntries 'a{sv}uu' 1 ids as 2 "$art_one" "$art_none" 0 500)"
    expect "ListEntries carries the snap's token as art_snap" "$out" "\"art_snap\" s \"$snap_token\""
    expect "and the title picture's as art_title" "$out" "\"art_title\" s \"$title_token\""
    managed="$(as "$user" busctl --system call "$dest" "$opath" "$dest" ManageList 'a{sv}uu' 1 ids as 2 "$art_one" "$art_none" 0 500)"
    expect "ManageList carries the cover's token too" "$managed" "\"art\" s \"$art_token\""
    if echo "$managed" | grep -qE 'art_snap|art_title'; then bad "ManageList names a picture behind: '$managed'"; else pass "and names no picture behind (the console's own)"; fi
    expect "ListEntries carries the planted file's token as art" "$out" "\"art\" s \"$art_token\""
    expect "and \"\" for the entry without art" "$out" '"art" s ""'
    # ADR-048 A33: the ids that have no cover are left out, a repeated one is answered once.
    out="$(probe gd-art "$art_none,$art_one,$art_ghost,$art_one")"; echo "$out" | sed 's/^/    /'
    expect "OpenArt of a batch with one entry with art: ok, one record and one fd" "$out" '^ART status=ok covers=1 fds=1$'
    expect "it is that entry's: its id, its token and an O_RDONLY fd of the file" "$out" "^COVER id=$art_one token=$art_token kind=file flags=O_RDONLY mode=0640 bytes=14\$"
    expect "root cannot reopen it for writing: EROFS, the fd carries the read-only view" "$out" '^REOPEN art as root O_RDWR: EROFS'
    # RUY-1826: no fd without a cover (a placeholder pipe is a FIFO dbus-broker may not pass under SELinux).
    expect "OpenArt of an entry without a cover (it has a title picture) and an id no entry has: ok and nothing" "$(probe gd-art "$art_none,$art_ghost")" '^ART status=ok covers=0 fds=0$'
    expect "OpenArt with an id that is not one beside a good one: invalid-argument and no fd" "$(probe gd-art "$art_one,../$art_one")" '^ART status=invalid-argument covers=0 fds=0$'
    expect "OpenArt of no id: invalid-argument and no fd" "$(probe gd-art "")" '^ART status=invalid-argument covers=0 fds=0$'
    expect "$unit is still active after those answers (still on the bus)" "$(systemctl is-active "$unit")" '^active$'
    expect "$user may call OpenArt (its method_callers; the service answers it)" "$(as "$user" busctl --system call "$dest" "$opath" "$dest" OpenArt as 1 not-an-id)" '^sa\(ssh\) "invalid-argument" 0$'
    expect "a profile uid may not call OpenArt" "$(as "$profile_uid" busctl --system call "$dest" "$opath" "$dest" OpenArt as 1 "$art_one")" 'Access denied|AccessDenied'
    expect "a profile uid may not call DeleteArtwork" "$(as "$profile_uid" busctl --system call "$dest" "$opath" "$dest" DeleteArtwork)" 'Access denied|AccessDenied'
    expect "$user may call DeleteArtwork (its method_callers): ok" "$(as "$user" busctl --system call "$dest" "$opath" "$dest" DeleteArtwork)" '^s "ok"$'
    out="$(ls -A "$art_dir" 2>&1)"
    if [ -z "$out" ]; then pass "DeleteArtwork emptied $art_dir"; else bad "DeleteArtwork left in $art_dir: $(echo "$out" | tr '\n' ' ')"; fi
    out="$(call ListEntries 'a{sv}uu' 1 ids as 1 "$art_one" 0 500)"
    expect "ListEntries then carries \"\" as art" "$out" '"art" s ""'
    expect "and as art_snap" "$out" '"art_snap" s ""'
    unplant
}

# first_row <table>: "<sha1> <title>" of the first row of a kept identification table (ruya_romfetch_wire::table,
# version 1: magic RFTB, version, rows u32, then sha1, has_crc u8, crc32 u32 and the title as len u16 + UTF-8).
first_row() {
    python3 -I - "$1" <<'PY'
import struct, sys
b = open(sys.argv[1], "rb").read()
if b[:5] != b"RFTB\x01" or struct.unpack_from("<I", b, 5)[0] == 0:
    sys.exit("not a table with a row")
at = 9
sha = b[at:at + 40].decode("ascii")
at += 40 + 1 + 4
n = struct.unpack_from("<H", b, at)[0]
print(sha, b[at + 2:at + 2 + n].decode("utf-8"))
PY
}

# header_of <id>: the copier header of an entry in the index on disk (ADR-048 A23; 0 when it has none).
header_of() {
    python3 -I -c 'import json, sys; print([e.get("header", 0) for e in json.load(open(sys.argv[1]))["entries"] if e["id"] == sys.argv[2]])' "$index" "$1" 2>&1
}

# match_of <id>: "<match> <title>" of an entry in the index on disk ("-" when it has no match).
match_of() {
    python3 -I -c 'import json, sys; e = {e["id"]: e for e in json.load(open(sys.argv[1]))["entries"]}[sys.argv[2]]; print(e.get("match", "-"), e["title"])' "$index" "$1" 2>&1
}

check_ident() {
    local props want out since row sha title
    echo "--- ident: identification through ruya-romfetch (ADR-048 A14, RUY-1418; needs the Internet)"
    props="$(systemctl show "$unit" -p PrivateNetwork -p RestrictAddressFamilies 2>&1 | tr -d '\r')"
    for want in PrivateNetwork=yes RestrictAddressFamilies=AF_UNIX; do
        if echo "$props" | grep -qxF "$want"; then pass "the service keeps $want"; else bad "the service lacks $want: '$(echo "$props" | grep "^${want%%=*}=")'"; fi
    done
    # The setting and the table as they were: unplant puts them back.
    artwork_keep || { bad "cannot read the artwork setting"; return; }
    if [ ! -d "$work/ident-backup" ]; then
        private_dir "$work/ident-backup" || { bad "cannot make $work/ident-backup"; return; }
        [ -f "$table" ] && mv "$table" "$work/ident-backup/"
    fi
    # Artwork off: the start's pass finds an unidentified entry and no table, and connects to nothing. Asked for
    # before write_index, which stops the service.
    expect "SetSetting turns artwork off" "$(call SetSetting sv artwork b false)" '^s "ok"$'
    backup_index
    { entry "$coll" "$id_unknown" && file "$coll" "$id_unknown" unknown.nes; } || { bad "cannot make the ident entry"; return; }
    write_index "$coll" "$id_unknown:unknown.nes" || { bad "cannot write $index"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    since="$(now)"
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    # The fence: the start's pass of $sys says what it did (fetched nothing, or a table); no table before that proves nothing.
    wait_for "$ident_wait" journal_says "$since" "$unit" "identification: $sys: "
    if [ -e "$table" ]; then bad "artwork off: a table of $sys was fetched"; else pass "artwork off: no table of $sys is fetched"; fi
    out="$(journalctl -u "$unit" --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "artwork off: the service says it fetches nothing" "$out" "^ruya-gamedata: identification: $sys: no table, and artwork is off: nothing fetched$"
    out="$(journalctl -u 'ruya-romfetch@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    if echo "$out" | grep -q "dat $sys"; then bad "artwork off: the helper was asked: '$(echo "$out" | grep "dat $sys" | head -1)'"
    else pass "artwork off: the helper is not asked"; fi
    # Artwork on: the service asks the helper through its path socket, PrivateNetwork=yes and AF_UNIX only.
    expect "SetSetting turns artwork on" "$(call SetSetting sv artwork b true)" '^s "ok"$'
    # The fetch's outcome: the table it kept, or the reason it has none ("...; asked again later" when
    # the server could not be reached, RUY-1442, else "...; not asked again until the next start").
    wait_for "$ident_wait" journal_says "$since" "$unit" "identification: $sys: (table of [0-9]+ rows|.*; asked again later|.*; not asked again until the next start)$"
    expect_modes "$table" "600 $gd_user"
    out="$(journalctl -u "$unit" --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the service kept the table the helper sent" "$out" "^ruya-gamedata: identification: $sys: table of [1-9][0-9]* rows$"
    expect "an unknown sha1 stays unidentified" "$(match_of "$id_unknown")" '^- '
    # A known sha1 (the kept table's first row): planted, then matched offline at the next start. Its entry has a copier
    # header, as the mover writes a headered dump's (ADR-048 A23: the sha1 is the dump's): the match keeps it.
    row="$(first_row "$table" 2>&1)"
    sha="${row%% *}"; title="${row#* }"
    if ! echo "$sha" | grep -qE '^[0-9a-f]{40}$'; then bad "the kept table has no row: '$row'"; return; fi
    { entry "$coll" "$id_known" && file "$coll" "$id_known" known.nes; } || { bad "cannot make the known entry"; return; }
    write_index "$coll" "$id_unknown:unknown.nes" "$id_known:known.nes" || { bad "cannot write $index"; return; }
    python3 -I -c 'import json, sys; p, i, s = sys.argv[1:]; d = json.load(open(p)); [(e.update(header=8), [m.update(sha1=s) for m in e["members"]]) for e in d["entries"] if e["id"] == i]; json.dump(d, open(p, "w"))' "$index" "$id_known" "$sha" \
        || { bad "cannot plant the known sha1"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    since="$(now)"
    restart_unit || { bad "$unit did not answer after the restart"; return; }
    # The offline match writes the index, then says so (a pass that matched nothing says nothing: a fake withholds the line).
    wait_for "$ident_wait" journal_says "$since" "$unit" "identification: $sys: [0-9]+ entries identified"
    expect "a known sha1 identifies: its match and title are the row's" "$(match_of "$id_known")" "^$sha $(printf '%s' "$title" | sed 's/[][\.*^$()+?{}|]/\\&/g')$"
    out="$(journalctl -u "$unit" --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the identified entry keeps its copier header (ADR-048 A23)" "$(header_of "$id_known")" '^\[8\]$'
    expect "the service says it identified it" "$out" "^ruya-gamedata: identification: $sys: 1 entries identified$"
    out="$(journalctl -u 'ruya-romfetch@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    if echo "$out" | grep -q "dat $sys"; then bad "a kept table was fetched again"; else pass "a kept table is not fetched again"; fi
    unplant
}

# write_drive <dir> < python: runs the python on stdin, which writes a fixture drive into <dir> with put(<path below
# it>, <bytes>) (folders 0755, files 0644) and cue([(<track file>, <mode>)...]), the text of a cue sheet; io, os and
# zipfile are imported (python3's zipfile writes the archives).
write_drive() {
    python3 -I -c "import io, os, sys, zipfile
root = sys.argv[1]
def put(rel, data):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), mode=0o755, exist_ok=True)
    with open(p, 'wb') as f:
        f.write(data)
    os.chmod(p, 0o644)
def cue(tracks):
    return ''.join('FILE \"%s\" BINARY\n  TRACK %02d %s\n    INDEX 01 00:00:00\n' % (t, n + 1, m) for n, (t, m) in enumerate(tracks)).encode()
$(cat)" "$1"
}

# import_drive <dir> [nolink]: the fixture drive of check_import.
import_drive() {
    write_drive "$1" <<'PY'
put("good.nes", os.urandom(256))
put("cue/Game.cue", cue([("Game (Track 1).bin", "MODE1/2352"), ("Game (Track 2).bin", "AUDIO"), ("Game (Track 3).bin", "AUDIO")]))
for n in (1, 2, 3):
    put("cue/Game (Track %d).bin" % n, os.urandom(2352))
put("cue/Missing.cue", cue([("Missing.bin", "MODE1/2352")]))
put("m3u/Game.m3u", b"Game (Disc 1).cue\nGame (Disc 2).cue\n")
for n in (1, 2):
    put("m3u/Game (Disc %d).cue" % n, cue([("Game (Disc %d).bin" % n, "MODE2/2352")]))
    put("m3u/Game (Disc %d).bin" % n, os.urandom(4096))
inner = io.BytesIO()
with zipfile.ZipFile(inner, "w") as z:
    z.writestr("x.nes", b"x")
archive = io.BytesIO()
with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("Set/Set.cue", cue([("Set.bin", "MODE1/2352")]))
    z.writestr("Set/Set.bin", os.urandom(4096))
    z.writestr("../evil.nes", b"evil")
    z.writestr("inner.zip", inner.getvalue())
put("zip/Set.zip", archive.getvalue())
PY
    # A stick's vfat or exFAT has no symlinks (`import_drive <dir> nolink`).
    [ "${2:-}" = nolink ] || ln -s /etc/shadow "$1/link.nes"
}

# zipped_drive <dir>: a cartridge in a zip, a loose one of another system beside it (RUY-2060) and a disc image in a zip,
# which only the import can check (ADR-048 A25 point 2).
zipped_drive() {
    write_drive "$1" <<'PY'
archive = io.BytesIO()
with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("Zipped.nes", os.urandom(256))
put("cart.zip", archive.getvalue())
disc = io.BytesIO()
with zipfile.ZipFile(disc, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("Zipped.iso", os.urandom(4096))
put("disc.zip", disc.getvalue())
put("beside.gb", os.urandom(128))
PY
}

# headered_smc <dir>: Headered.smc, a 1024-byte dump behind a 512-byte copier header (ADR-048 A23), written into
# <dir>/snes; prints the dump's sha1.
headered_smc() {
    mkdir -p "$1/snes" && chmod 0755 "$1/snes" || return
    head -c 1536 /dev/urandom > "$1/snes/Headered.smc" && chmod 0644 "$1/snes/Headered.smc" || return
    tail -c 1024 "$1/snes/Headered.smc" | sha1sum | cut -c1-40
}

# track_sets <dir>: two sets whose primary is not their first track. gdi/Disc.gdi (ADR-048 A26): two data tracks, the
# last one the larger, and an audio track larger than both. pregap/Pregap.cue (A29): its first data track holds a pregap
# of two seconds before the Saturn system identifier at INDEX 01, its second one is the larger.
track_sets() {
    write_drive "$1" <<'PY'
put("gdi/Disc.gdi", b"3\n1 0 4 2352 t1.bin 0\n2 756 0 2352 t2.raw 0\n3 45000 4 2352 t3.bin 0\n")
for name, sectors in (("t1.bin", 1), ("t2.raw", 3), ("t3.bin", 2)):
    put("gdi/" + name, os.urandom(sectors * 2352))
track = "FILE \"%s\" BINARY\n  TRACK %02d MODE1/2352\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\n"
put("pregap/Pregap.cue", (track % ("p1.bin", 1) + track % ("p2.bin", 2)).encode())
# A raw Mode 1 sector (ECMA-130 section 14): the sync, the header (its last byte the mode), the data at 16.
head = b"\x00" + b"\xff" * 10 + b"\x00" + b"\x00\x02\x00\x01"
put("pregap/p1.bin", bytes(150 * 2352) + (head + b"SEGA SEGASATURN ").ljust(2352, b"\0") + os.urandom(2352))
put("pregap/p2.bin", os.urandom(160 * 2352))
PY
}

# journal_problems <journal> [member-missing]: the helper journalled each problem of the import's drive with its
# file and entry (RUY-1868); the import's also its cue with a missing track (a scan tells that one as incomplete).
journal_problems() {
    local want wants=('link-or-device: "link\.nes"' 'unsafe-path: "zip/Set\.zip" entry "\.\./evil\.nes"'
        'nested-archive: "zip/Set\.zip" entry "inner\.zip"')
    [ "${2:-}" = member-missing ] && wants+=('member-missing: "cue/Missing\.cue"')
    for want in "${wants[@]}"; do
        expect "the helper's journal names the problem ${want%%:*} with its file" "$1" "^ruya-romimport: problem $want\$"
    done
}

check_import() {
    local out props drive job since u name want sha dump
    echo "--- import: the ROM import helper (ruya-romimport@, ADR-048 A11 points 4-5)"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    if [ "$(systemctl is-active ruya-romimport.socket 2>&1 | tr -d '\r')" = active ]; then pass "ruya-romimport.socket is active"; else bad "ruya-romimport.socket is not active"; fi
    expect_modes "$imp_sock" "600 $gd_user"
    out="$(stat -c '%a %U %G' "$romstage" 2>&1 | tr -d '\r')"
    if [ "$out" = "2770 $gd_user $stage_group" ]; then pass "$romstage is 2770 $gd_user:$stage_group"; else bad "$romstage is '$out', want 2770 $gd_user $stage_group"; fi
    for u in "$imp_user" "$gd_user"; do
        if id -nG "$u" 2>/dev/null | tr -d '\r' | grep -qw "$stage_group"; then pass "$u is in $stage_group"; else bad "$u is not in $stage_group"; fi
    done
    # The unit as systemd reads it: an instance of the template, never started here.
    props="$(systemctl show ruya-romimport@check.service -p User -p CapabilityBoundingSet -p AmbientCapabilities -p PrivateNetwork \
        -p RestrictAddressFamilies -p MemoryMax -p RuntimeMaxUSec -p TasksMax -p NoNewPrivileges -p SystemCallFilter 2>&1 | tr -d '\r')"
    # `RestrictAddressFamilies=none` in the unit is an empty allow-list, which systemd 259 shows as an EMPTY value;
    # a unit that sets nothing shows `~` (an empty deny-list), so the empty value is the strict answer (the VM,
    # 2026-12-01: ruya-romimport@ `=`, sshd.service `=~`).
    for want in "User=$imp_user" "CapabilityBoundingSet=" "AmbientCapabilities=" "PrivateNetwork=yes" "RestrictAddressFamilies=" \
        "MemoryMax=536870912" "RuntimeMaxUSec=1h" "TasksMax=1" "NoNewPrivileges=yes"; do
        if echo "$props" | grep -qxF "$want"; then pass "the helper unit has $want"; else bad "the helper unit lacks $want: '$(echo "$props" | grep "^${want%%=*}=")'"; fi
    done
    out=" $(echo "$props" | prop SystemCallFilter) "
    for name in recvmsg sendto getsockopt; do
        case "$out" in *" $name "*) pass "its syscall filter keeps $name (its own connection)" ;; *) bad "its syscall filter lacks $name: the helper cannot use its connection" ;; esac
    done
    for name in socket connect bind listen accept accept4; do
        case "$out" in *" $name "*) bad "its syscall filter allows $name (~@network-io)" ;; *) pass "its syscall filter refuses $name" ;; esac
    done
    drive="$work/import-drive"
    job="$romstage/check-$$"
    rm -rf "$drive"; mkdir -p "$drive" && chmod 0755 "$work" "$drive"
    { import_drive "$drive" && track_sets "$drive" && dump="$(headered_smc "$drive")"; } || { bad "cannot make the fixture drive"; return; }
    since="$(now)"
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romimport "$drive" "$job" 2>&1 | tr -d '\r')"
    echo "$out" | grep -E '^(ENTRY|PROBLEM|DONE|FAILED|REFUSED|EOF)' | sed 's/^/    /'
    expect "the loose file is one entry of one disc" "$out" '^ENTRY file path=good\.nes inner= members=1 discs=1 '
    expect "the headered .smc's hash is its dump's, after the 512 bytes (ADR-048 A23)" "$out" \
        "^ENTRY file path=snes/Headered\.smc inner= members=1 discs=1 primary=$dump "
    sha="$(sha1sum "$drive/cue/Game (Track 1).bin" | cut -c1-40)"
    expect "the cue and its three tracks are one entry of one disc, its hash the data track's" "$out" \
        "^ENTRY cue path=cue/Game\.cue inner= members=4 discs=1 primary=$sha names=Game\.cue,Game \(Track 1\)\.bin,Game \(Track 2\)\.bin,Game \(Track 3\)\.bin "
    sha="$(sha1sum "$drive/m3u/Game (Disc 1).bin" | cut -c1-40)"
    expect "the m3u of two discs is one entry, its hash the first disc's, its disc count 2 (RUY-1591)" "$out" \
        "^ENTRY m3u path=m3u/Game\.m3u inner= members=5 discs=2 primary=$sha names=Game\.m3u,Game \(Disc 1\)\.cue,Game \(Disc 1\)\.bin,Game \(Disc 2\)\.cue,Game \(Disc 2\)\.bin "
    expect "the zip's cue set is one entry of one disc" "$out" '^ENTRY cue path=zip/Set\.zip inner=Set/Set\.cue members=2 discs=1 '
    sha="$(sha1sum "$drive/gdi/t3.bin" | cut -c1-40)"
    expect "the gdi's hash is its largest data track's, never the larger audio track's (ADR-048 A26)" "$out" \
        "^ENTRY gdi path=gdi/Disc\.gdi inner= members=4 discs=1 primary=$sha names=Disc\.gdi,t1\.bin,t2\.raw,t3\.bin "
    sha="$(sha1sum "$drive/pregap/p2.bin" | cut -c1-40)"
    expect "the pregap cue's hash is its largest data track's, its boot track the first one at INDEX 01 (ADR-048 A29)" "$out" \
        "^ENTRY cue path=pregap/Pregap\.cue inner= members=3 discs=1 primary=$sha names=Pregap\.cue,p1\.bin,p2\.bin staged=[0-9,]+ boot=1@352800$"
    expect "the symlink is refused, never followed" "$out" '^PROBLEM link-or-device path=link\.nes inner=$'
    expect "the zip's ../ entry is refused" "$out" '^PROBLEM unsafe-path path=zip/Set\.zip inner=\.\./evil\.nes$'
    expect "the zip inside the zip is not unpacked" "$out" '^PROBLEM nested-archive path=zip/Set\.zip inner=inner\.zip$'
    expect "the cue with a missing track is refused" "$out" '^PROBLEM member-missing path=cue/Missing\.cue inner=$'
    expect "the job is done with seven entries" "$out" '^DONE walked=[0-9]+ entries=7 problems=4 bytes=[0-9]+ not_games=0$'
    if [ "$(echo "$out" | grep -c '^ENTRY')" = 7 ]; then pass "no set member is an entry of its own"; else bad "$(echo "$out" | grep -c '^ENTRY') entries, want 7"; fi
    out2="$(echo "$out" | grep '^STAGED')"
    if [ "$(echo "$out2" | grep -c .)" = 20 ] && ! echo "$out2" | grep -vqE "^STAGED [0-9]+ 640 $imp_user $stage_group [0-9]+$"; then
        pass "the 20 members are staged, each named by a number, 640 $imp_user:$stage_group"
    else bad "the staged files: '$(echo "$out2" | head -3 | tr '\n' ' ')'"; fi
    out="$(python3 -I "$helpers/vm-roms-probe.py" romimport "$drive" "$job-root" 2>&1 | tr -d '\r')"
    expect "root is not the peer" "$out" '^REFUSED not-the-peer$'
    out="$(setpriv --reuid=nobody --regid=nobody --clear-groups -- python3 -I "$helpers/vm-roms-probe.py" romimport "$drive" "/tmp/ruya-romimport-nobody-$$" 2>&1 | tr -d '\r')"
    expect "nobody cannot reach the socket" "$out" '^CONNECT EACCES$'
    out="$(journalctl -u 'ruya-romimport@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the helper's journal line has the job's totals" "$out" '^ruya-romimport: done: [0-9]+ walked, 7 entries, 4 problems, [0-9]+ bytes staged$'
    expect "and the refused peer" "$out" '^ruya-romimport: refused: not-the-peer$'
    journal_problems "$out" member-missing
    if echo "$out" | grep -qE 'good\.nes|Game|Headered|Disc|Pregap'; then bad "the helper's journal names a file that is no problem: '$(echo "$out" | grep -E 'good|Game|Headered|Disc|Pregap' | head -1)'"
    else pass "the helper's journal names no file that is no problem"; fi
    echo "    $(systemd-analyze security ruya-romimport@check.service --no-pager 2>&1 | grep -i 'overall exposure' | tr -d '\r')"
    rm -rf "${job:?}" "$job-root" "/tmp/ruya-romimport-nobody-$$" "$drive"
    check_import_bus
}

check_scan() {
    local out drive since before after
    echo "--- scan: the ROM import helper's scan (ruya-romimport@, ADR-048 A16 point 2)"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    drive="$work/scan-drive"
    rm -rf "$drive"; mkdir -p "$drive" && chmod 0755 "$work" "$drive"
    import_drive "$drive" || { bad "cannot make the fixture drive"; return; }
    # Two files that are no game (A16 point 3): counted, never an entry, never a problem.
    printf 'read me\n' > "$drive/README.txt"; printf 'jpg' > "$drive/cover.jpg"; chmod 0644 "$drive/README.txt" "$drive/cover.jpg"
    before="$(ls -A "$romstage" 2>&1 | tr -d '\r' | sort)"
    since="$(now)"
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romscan "$drive" 2>&1 | tr -d '\r')"
    echo "$out" | grep -E '^(SCANENTRY|INCOMPLETE|PROBLEM|SCANDONE|FAILED|REFUSED|EOF)' | sed 's/^/    /'
    expect "the loose file is one entry of its system, its size from the drive" "$out" '^SCANENTRY file group=nes members=1 discs=1 unchecked=0 bytes=256 names=good\.nes$'
    expect "the cue and its three tracks are one entry that needs a system" "$out" \
        '^SCANENTRY cue group=- members=4 discs=1 unchecked=0 bytes=[0-9]+ names=Game\.cue,Game \(Track 1\)\.bin,Game \(Track 2\)\.bin,Game \(Track 3\)\.bin$'
    expect "the m3u of two discs is one entry, its disc count 2" "$out" \
        '^SCANENTRY m3u group=- members=5 discs=2 unchecked=0 bytes=[0-9]+ names=Game\.m3u,Game \(Disc 1\)\.cue,Game \(Disc 1\)\.bin,Game \(Disc 2\)\.cue,Game \(Disc 2\)\.bin$'
    expect "the zip's cue set is one entry, read from its header and its descriptor" "$out" '^SCANENTRY cue group=- members=2 discs=1 unchecked=0 bytes=[0-9]+ names=Set\.cue,Set\.bin$'
    expect "the cue with a missing track is incomplete, named by its stem and the missing file" "$out" '^INCOMPLETE title=Missing missing=Missing\.bin$'
    expect "the symlink is refused, never followed" "$out" '^PROBLEM link-or-device path=link\.nes inner=$'
    expect "the zip's ../ entry is refused" "$out" '^PROBLEM unsafe-path path=zip/Set\.zip inner=\.\./evil\.nes$'
    expect "the zip inside the zip is not opened" "$out" '^PROBLEM nested-archive path=zip/Set\.zip inner=inner\.zip$'
    expect "the scan ends with its totals: two files no game, one set incomplete, three problems" "$out" \
        '^SCANDONE files=[0-9]+ folders=[0-9]+ not_games=2 incomplete=1 problems=3$'
    if [ "$(echo "$out" | grep -c '^SCANENTRY')" = 4 ]; then pass "four entries, no set member and no file that is no game among them"
    else bad "$(echo "$out" | grep -c '^SCANENTRY') entries, want 4"; fi
    if echo "$out" | grep -qE '^(ENTRY|PROGRESS|DONE|STAGED) '; then bad "the scan imported: '$(echo "$out" | grep -E '^(ENTRY|PROGRESS|DONE|STAGED) ' | head -1)'"
    else pass "the scan sent no entry, progress or done of an import"; fi
    after="$(ls -A "$romstage" 2>&1 | tr -d '\r' | sort)"
    if [ "$before" = "$after" ]; then pass "the scan left the staging folder as it was"; else bad "the staging folder changed: '$(echo "$after" | tr '\n' ' ')'"; fi
    out="$(python3 -I "$helpers/vm-roms-probe.py" romscan "$drive" 2>&1 | tr -d '\r')"
    expect "root is not the peer" "$out" '^REFUSED not-the-peer$'
    out="$(journalctl -u 'ruya-romimport@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the helper's journal line has the scan's totals" "$out" '^ruya-romimport: scanned: [0-9]+ files, [0-9]+ folders, 2 not games, 1 incomplete, 3 problems$'
    journal_problems "$out"
    if echo "$out" | grep -qE 'good\.nes|Game|README'; then bad "the helper's journal names a file that is no problem: '$(echo "$out" | grep -E 'good|Game|README' | head -1)'"
    else pass "the helper's journal names no file that is no problem"; fi
    rm -rf "$drive"
    check_scan_boot_tree
    check_scan_bus
}

# boot_tree_drive <dir>: the owner's live USB stick (ADR-048 A20 point 10, RUY-1871; the shapes are
# ruya_systems::fixture's): a boot tree (isolinux.bin, kernel.img, pxeboot.img, efi/boot.img), a Linux live ISO, notes.md,
# a document, two pictures, a zip of three documents, and real-shaped games of four systems: an iNES cartridge, a GBA
# cartridge, a Saturn cue set (its track's System ID) and a GameCube disc (its magic word).
boot_tree_drive() {
    write_drive "$1" <<'PY'
def shaped(n, pieces):
    b = bytearray(n)
    for at, data in pieces:
        b[at:at + len(data)] = data
    return bytes(b)
put("isolinux/isolinux.bin", shaped(2048, [(0, b"\xfa\xea\x40\x7c"), (0x40, b"ISOLINUX 6.04")]))
put("isolinux/kernel.img", shaped(8192, [(0, b"MZ"), (0x1fe, b"\x55\xaa"), (0x202, b"HdrS")]))
put("images/pxeboot.img", shaped(4096, [(0, b"\x1f\x8b\x08\x00")]))
put("efi/boot.img", shaped(8192, [(0, b"\xeb\x3c\x90mkfs.fat"), (0x36, b"FAT12   "), (0x1fe, b"\x55\xaa")]))
pvd = 16 * 2048
put("Fedora-Live.iso", shaped(18 * 2048, [(pvd, b"\x01CD001\x01"), (pvd + 8, b"LINUX".ljust(32)),
    (pvd + 40, b"Fedora-WS-Live-44".ljust(32)), (17 * 2048, b"isolinux")]))
put("notes.md", b"# Notes\n\nBuy milk.\n")
put("Documents/report.pdf", b"%PDF-1.7 report")
put("Pictures/photo.jpg", b"\xff\xd8\xff\xe0\x00\x10")
put("Pictures/screen.png", b"\x89PNG\r\n\x1a\n")
docs = io.BytesIO()
with zipfile.ZipFile(docs, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("report.pdf", b"%PDF-1.7 report")
    z.writestr("budget.xlsx", b"PK budget")
    z.writestr("Letters/readme.txt", b"read me")
put("Documents.zip", docs.getvalue())
put("Games/Zelda.nes", shaped(16 + 16384 + 8192, [(0, b"NES\x1a\x01\x01"), (16, b"zelda")]))
put("Games/Advance.gba", shaped(32 * 1024, [(0xa0, b"ADVANCE"), (0xb2, b"\x96")]))
put("Games/Panzer/Panzer.cue", cue([("Panzer (Track 1).bin", "MODE1/2352")]))
put("Games/Panzer/Panzer (Track 1).bin", shaped(2 * 2048, [(0, b"SEGA SEGASATURN "), (0x20, b"panzer")]))
put("Games/Cube.iso", shaped(4096, [(0, b"GRUY01"), (0x1c, b"\xc2\x33\x9f\x3d"), (0x20, b"cube")]))
PY
}

# check_scan_boot_tree: the helper's scan and import of the boot-tree stick (ADR-048 A20, RUY-1871): the games of the four
# systems are entries, nothing needs a system, the boot tree, the ISO, the documents, the pictures and the zip's three
# members and notes.md are 12 not games, no problem; the import stages the games' 5 files only. notes.md is not a game:
# `md` needs the Mega Drive's SEGA at 0x100 (RUY-1903).
check_scan_boot_tree() {
    local out drive job
    echo "--- scan: the owner's boot-tree stick (ADR-048 A20, RUY-1871)"
    drive="$work/boot-drive"
    job="$romstage/check-boot-$$"
    rm -rf "$drive"; mkdir -p "$drive" && chmod 0755 "$work" "$drive"
    boot_tree_drive "$drive" || { bad "cannot make the boot-tree drive"; return; }
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romscan "$drive" 2>&1 | tr -d '\r')"
    echo "$out" | grep -E '^(SCANENTRY|INCOMPLETE|PROBLEM|SCANDONE|FAILED|REFUSED|EOF)' | sed 's/^/    /'
    expect "the iNES cartridge is the nes game" "$out" '^SCANENTRY file group=nes members=1 discs=1 unchecked=0 bytes=[0-9]+ names=Zelda\.nes$'
    expect "the GBA cartridge is the gba game" "$out" '^SCANENTRY file group=gba members=1 discs=1 unchecked=0 bytes=[0-9]+ names=Advance\.gba$'
    expect "the Saturn cue set is the saturn game by its track's signature" "$out" \
        '^SCANENTRY cue group=saturn members=2 discs=1 unchecked=0 bytes=[0-9]+ names=Panzer\.cue,Panzer \(Track 1\)\.bin$'
    expect "the GameCube disc is the gamecube game by its signature" "$out" '^SCANENTRY file group=gamecube members=1 discs=1 unchecked=0 bytes=4096 names=Cube\.iso$'
    if echo "$out" | grep -qE '^SCANENTRY .*names=notes\.md'; then bad "notes.md is an entry: '$(echo "$out" | grep -E 'names=notes\.md' | head -1)'"
    else pass "notes.md is no game (md needs the Mega Drive's SEGA, RUY-1903)"; fi
    if [ "$(echo "$out" | grep -c '^SCANENTRY')" = 4 ]; then pass "four entries: no boot file, ISO, document, picture or notes.md"
    else bad "$(echo "$out" | grep -c '^SCANENTRY') entries, want 4"; fi
    if echo "$out" | grep -q '^SCANENTRY .* group=- '; then bad "an entry needs a system: '$(echo "$out" | grep '^SCANENTRY .* group=- ' | head -1)'"
    else pass "nothing on the stick needs a system"; fi
    expect "the scan counts the other 12 files and zip members as not games, no problem" "$out" \
        '^SCANDONE files=[0-9]+ folders=[0-9]+ not_games=12 incomplete=0 problems=0$'
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romimport "$drive" "$job" 2>&1 | tr -d '\r')"
    echo "$out" | grep -E '^(ENTRY|PROBLEM|DONE|FAILED|REFUSED|EOF)' | sed 's/^/    /'
    expect "the import is done with the four entries, no problem and the scan's 12 not games" "$out" '^DONE walked=[0-9]+ entries=4 problems=0 bytes=[0-9]+ not_games=12$'
    if [ "$(echo "$out" | grep -c '^STAGED')" = 5 ]; then pass "the import staged the games' 5 files only"
    else bad "$(echo "$out" | grep -c '^STAGED') files staged, want 5"; fi
    if echo "$out" | grep -qE '^ENTRY .*names=(isolinux\.bin|kernel\.img|pxeboot\.img|boot\.img|Fedora-Live\.iso|report\.pdf|photo\.jpg|screen\.png)'; then
        bad "the import made an entry of a file that is no game: '$(echo "$out" | grep -E '^ENTRY .*names=(isolinux|kernel|pxeboot|boot|Fedora|report|photo|screen)' | head -1)'"
    else pass "no boot file, ISO, document or picture is an entry"; fi
    rm -rf "${job:?}" "$drive"
}

# scan_drive <dir>: the drive of the scan over the bus (the architect's list, RUY-1745): an nes file (256 bytes), a gb
# file (128), a cue of three tracks, an m3u whose second disc is missing, a README.txt and a cover.jpg (no games), a
# zip holding an sfc (512 bytes), Locked.zip (a zip whose entry is marked encrypted: the one problem a scan sees,
# RUY-1885) and dup.nes (64 bytes), the name and size of the entry check_scan_bus plants.
scan_drive() {
    write_drive "$1" <<'PY'
tracks = [("Game (Track 1).bin", "MODE1/2352"), ("Game (Track 2).bin", "AUDIO"), ("Game (Track 3).bin", "AUDIO")]
put("good.nes", os.urandom(256))
put("game.gb", os.urandom(128))
put("cue/Game.cue", cue(tracks))
for t, _ in tracks:
    put("cue/" + t, os.urandom(2352))
put("m3u/Two.m3u", b"Two (Disc 1).chd\nTwo (Disc 2).chd\n")
put("m3u/Two (Disc 1).chd", os.urandom(4096))
put("README.txt", b"read me\n")
put("cover.jpg", b"jpg")
archive = io.BytesIO()
with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("Mario.sfc", os.urandom(512))
put("zip/Mario.zip", archive.getvalue())
locked = io.BytesIO()
with zipfile.ZipFile(locked, "w") as z:
    z.writestr("Locked.nes", b"locked" * 16)
locked = bytearray(locked.getvalue())
# Its entry marked encrypted (general purpose bit 0, in the local and the central header): unsupported-archive.
for sig, at in ((b"PK\x03\x04", 6), (b"PK\x01\x02", 8)):
    i = locked.find(sig)
    while i >= 0:
        locked[i + at] |= 1
        i = locked.find(sig, i + 1)
put("zip/Locked.zip", bytes(locked))
put("dup.nes", os.urandom(64))
PY
}
# $scan_result_of, ScanResult's JSON on stdin: "STATE <status> <state> <status> <reason> files=.. folders=.. games=..
# bytes=.. duplicates=.. not_games=.. incomplete=.. problems=..", then "SYSTEM <id, - for ""> <games> <multi_disc> <bytes>
# <unchecked>" and "ROOM <id> <room>" per row, "INCOMPLETE <title>|<missing, comma-separated>" per incomplete set and "PROBLEM <file>|<member>|<reason>|<code>"
# per named problem (RUY-1885); nothing when it is no such answer.
scan_result_of='
import json, sys
try:
    status, rec, systems, incomplete, problems = json.load(sys.stdin)["data"]
except (ValueError, KeyError, TypeError):
    sys.exit(0)
get = lambda r, k: r.get(k, {}).get("data")
keys = ("files", "folders", "games", "bytes", "duplicates", "not_games", "incomplete", "problems")
print("STATE", status, get(rec, "state") or "-", get(rec, "status") or "-", get(rec, "reason") or "-", *("%s=%s" % (k, get(rec, k)) for k in keys))
for s in systems:
    print("SYSTEM", get(s, "system") or "-", get(s, "games"), get(s, "multi_disc"), get(s, "bytes"), get(s, "unchecked"))
    print("ROOM", get(s, "system") or "-", get(s, "room"))
for i in incomplete:
    print("INCOMPLETE %s|%s" % (get(i, "title"), ",".join(get(i, "missing") or [])))
for p in problems:
    print("PROBLEM %s|%s|%s|%s" % (get(p, "file"), get(p, "member"), get(p, "reason"), get(p, "code")))
'
# The ScanFinished signals busctl monitor wrote: "FINISHED <scan>" per signal.
scan_signals_of='
import json, sys
for line in sys.stdin:
    try:
        m = json.loads(line)
    except ValueError:
        continue
    data = m.get("payload", {}).get("data", [])
    if m.get("member") == "ScanFinished" and data:
        print("FINISHED", data[0])
'
# shell_call <member> <signature> <arguments>...: GameData1 as ruya-shell.
shell_call() { as ruya-shell busctl --system call "$dest" "$opath" "$dest" "$@"; }
# scan_as_shell <volume>: ruya-shell's Scan; prints the scan id, or nothing.
scan_as_shell() { shell_call Scan s "$1" | sed -n 's/^ss "ok" "\(scan-[0-9]*\)"$/\1/p'; }
# scan_wait <scan>: ScanResult (as $scan_result_of prints it) once the scan ended or is no longer held (an answer that is
# not ok: it never ends then), or its last answer after $imp_wait s.
scan_wait() {
    scan_out=""
    wait_for "$imp_wait" scan_ended "$1"
    echo "$scan_out"
}
scan_ended() {
    scan_out="$(as ruya-shell busctl --system --json=short call "$dest" "$opath" "$dest" ScanResult s "$1" | bus_json "$scan_result_of")"
    case "$scan_out" in "STATE ok finished "*) return 0 ;; "STATE ok "*|"") return 1 ;; *) return 0 ;; esac
}
# index_entries: "<id> <system or -> <member names, comma-separated>" per entry of the index, sorted.
index_entries() {
    python3 -I -c '
import json, sys
try:
    entries = json.load(open(sys.argv[1], encoding="utf-8"))["entries"]
except (OSError, ValueError, KeyError):
    entries = []
for e in sorted(entries, key=lambda e: e["id"]):
    print(e["id"], e["system"] or "-", ",".join(m["name"] for m in e["members"]))
' "$index" 2>&1 | tr -d '\r'
}
# What a scan never changes (A16 point 2), of the service's writable places: the staging folder's entries and its
# bytes, the collection's bytes, the index, the job table and pending.json. Its state folder also takes the
# identification tables a restarted service may fetch meanwhile, so it is not measured whole.
gamedata_writes() {
    ls -A "$romstage" 2>&1 | tr -d '\r'
    du -sb "$romstage" "$coll" 2>&1 | tr -d '\r' | cut -f1
    sha256sum "$index" "$state/jobs" "$state/pending.json" 2>/dev/null | tr -d '\r' | cut -c1-64
}

# zips_drive <dir>: the zip profile's drive (RUY-1868): Goku.zip, a TorrentZip of one gba game (the comment
# TORRENTZIPPED- and the central directory's CRC, deflated with flag 0x2, made by MS-DOS 0.0, 1996-12-24 23:32), and
# Sonic.7z, one nes game through a copy coder (7z's simplest container; python3 writes no LZMA 7z).
zips_drive() {
    write_drive "$1" <<'PY'
import struct, zlib
def torrentzip(name, data):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        info = zipfile.ZipInfo(name, date_time=(1996, 12, 24, 23, 32, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.create_system = 0
        info.create_version = 0
        z.comment = b"TORRENTZIPPED-00000000"
        z.writestr(info, data, compresslevel=9)
    b = bytearray(out.getvalue())
    end = len(b) - 22 - 22
    size, at = struct.unpack_from("<II", b, end + 12)
    # zipfile writes its own flags: TorrentZip's 0x2 (maximum compression) in both headers, then the CRC.
    struct.pack_into("<H", b, 6, 0x02)
    struct.pack_into("<H", b, at + 8, 0x02)
    b[-8:] = b"%08X" % zlib.crc32(bytes(b[at:at + size]))
    return bytes(b)
def num(n):
    if n < 0x80:
        return bytes([n])
    for i in range(1, 8):
        if n < 1 << (7 * (i + 1)):
            return bytes([((0xFF << (8 - i)) & 0xFF) | (n >> (8 * i))]) + (n & ((1 << (8 * i)) - 1)).to_bytes(i, "little")
    return b"\xff" + n.to_bytes(8, "little")
def seven_z(name, data):
    h = b"\x01\x04"
    h += b"\x06" + num(0) + num(1) + b"\x09" + num(len(data)) + b"\x00"
    h += b"\x07\x0b" + num(1) + b"\x00" + num(1) + b"\x01\x00" + b"\x0c" + num(len(data)) + b"\x00"
    h += b"\x08\x0a\x01" + struct.pack("<I", zlib.crc32(data)) + b"\x00"
    h += b"\x00"
    names = name.encode("utf-16-le") + b"\x00\x00"
    h += b"\x05" + num(1) + b"\x11" + num(len(names) + 1) + b"\x00" + names + b"\x00"
    h += b"\x00"
    start = struct.pack("<QQI", len(data), len(h), zlib.crc32(h))
    return b"7z\xbc\xaf\x27\x1c\x00\x04" + struct.pack("<I", zlib.crc32(start)) + start + data + h
put("Goku.zip", torrentzip("Goku (TorrentZip).gba", bytes((n * 7 + n // 251) & 0xFF for n in range(262144))))
put("Sonic.7z", seven_z("Sonic (7z).nes", os.urandom(40976)))
PY
}

check_zips() {
    local stick drive job out since
    echo "--- zips: the ROM zip profile (RUY-1868, ADR-048 A11 point 5): a TorrentZip zip and a 7z"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    stick="$(import_stick)"
    if [ -n "$stick" ]; then drive="${stick#* }/ruya-roms-zips"
    else echo "    no stick in $media: the drive is a folder of $work"; drive="$work/zips-drive"; fi
    job="$romstage/check-zips-$$"
    rm -rf "$drive"; mkdir -p "$drive" && chmod 0755 "$drive"
    [ -n "$stick" ] || chmod 0755 "$work"
    zips_drive "$drive" || { bad "cannot write the zip profile's drive at $drive"; rm -rf "$drive"; return; }
    sync
    expect "the zip is a TorrentZip: its end record's comment" "$(tail -c 22 "$drive/Goku.zip" | tr -d '\0')" '^TORRENTZIPPED-[0-9A-F]{8}$'
    since="$(now)"
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romscan "$drive" 2>&1 | tr -d '\r')"
    echo "$out" | grep -E '^(SCANENTRY|PROBLEM|SCANDONE|FAILED|REFUSED|EOF)' | sed 's/^/    /'
    expect "the scan lists the TorrentZip's gba game" "$out" '^SCANENTRY file group=gba members=1 discs=1 unchecked=0 bytes=262144 names=Goku \(TorrentZip\)\.gba$'
    expect "the scan lists the 7z's nes game" "$out" '^SCANENTRY file group=nes members=1 discs=1 unchecked=0 bytes=40976 names=Sonic \(7z\)\.nes$'
    expect "the scan ends with two files and no problem" "$out" '^SCANDONE files=2 folders=[0-9]+ not_games=0 incomplete=0 problems=0$'
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romimport "$drive" "$job" 2>&1 | tr -d '\r')"
    echo "$out" | grep -E '^(ENTRY|PROBLEM|DONE|FAILED|REFUSED|EOF)' | sed 's/^/    /'
    expect "the import stages the TorrentZip's game" "$out" '^ENTRY file path=Goku\.zip inner=Goku \(TorrentZip\)\.gba members=1 discs=1 '
    expect "the import stages the 7z's game" "$out" '^ENTRY file path=Sonic\.7z inner=Sonic \(7z\)\.nes members=1 discs=1 '
    expect "the import is done with two entries and no problem" "$out" '^DONE walked=[0-9]+ entries=2 problems=0 bytes=[0-9]+ not_games=0$'
    out="$(journalctl -u 'ruya-romimport@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the helper's journal has the scan's totals, no problem" "$out" '^ruya-romimport: scanned: 2 files, [0-9]+ folders, 0 not games, 0 incomplete, 0 problems$'
    expect "and the import's, no problem" "$out" '^ruya-romimport: done: [0-9]+ walked, 2 entries, 0 problems, [0-9]+ bytes staged$'
    if echo "$out" | grep -q '^ruya-romimport: problem '; then bad "the helper journalled a problem: '$(echo "$out" | grep '^ruya-romimport: problem ' | head -1)'"
    else pass "the helper journalled no problem"; fi
    rm -rf "${job:?}" "$drive"; sync
}

# signature_drive <dir>: Signed.iso, a sparse synthetic xiso (RUY-1899): the xdvdfs volume descriptor at 0x10000
# (MICROSOFT*XBOX*MEDIA, the root's sector 0x108 and size 2048, u32 LE), the root's one record default.xbe padded
# with 0xff to its sector's end, zero elsewhere (written with seeks); the file ends after the root (542720 bytes). It is
# byte for byte ruya_systems::fixture::xiso(&["default.xbe"]), the image that the helper's and the mover's tests file as xbox.
# Ps1.bin and Ps2.iso (RUY-1900) are byte for byte ruya_systems::fixture::ps1_disc("ridge") and ps2_disc("gt3"), the
# discs the helper's scan test files as psx and ps2 (ECMA-119: the primary volume descriptor at block 16, the terminator
# at 17, the root at 18 holding ".", "..", SYSTEM.CNF;1 and the executable, each file from the next free block; a raw
# sector has the sync, its BCD address of block + 150, mode 2 and a data subheader): 21 sectors each, 49392 and 43008
# bytes.
signature_drive() {
    write_drive "$1" <<'PY'
import struct
name = b"default.xbe"
record = struct.pack("<HHIIBB", 0, 0, 0x30, 0x1000, 0x20, len(name)) + name
record += b"\xff" * (-len(record) % 4)
p = os.path.join(root, "Signed.iso")
with open(p, "wb") as f:
    f.seek(0x10000)
    f.write(b"MICROSOFT*XBOX*MEDIA" + struct.pack("<II", 0x108, 2048))
    f.seek(0x108 * 2048)
    f.write(record + b"\xff" * (2048 - len(record)))
os.chmod(p, 0o644)
def both(v):
    return struct.pack("<I", v) + struct.pack(">I", v)
def rec(name, directory, lba, n):
    r = bytearray(33)
    r[2:10] = both(lba)
    r[10:18] = both(n)
    r[25] = 2 if directory else 0
    r[28:32] = b"\x01\x00\x00\x01"
    r[32] = len(name)
    r += name
    if len(r) % 2:
        r += b"\x00"
    r[0] = len(r)
    return bytes(r)
def iso(raw, system_id, entries):
    root = rec(b"\x00", True, 18, 2048) + rec(b"\x01", True, 18, 2048)
    nxt, files = 19, []
    for n, data in entries:
        root += rec(n, False, nxt, len(data))
        files.append((nxt, data))
        nxt += max(1, -(-len(data) // 2048))
    root += b"\x00" * (2048 - len(root))
    pvd = bytearray(2048)
    pvd[0:7] = b"\x01CD001\x01"
    pvd[8:40] = system_id.ljust(32)
    pvd[40:72] = b"RUYA".ljust(32)
    pvd[80:88] = both(nxt)
    pvd[120:128] = b"\x01\x00\x00\x01" * 2
    pvd[128:132] = b"\x00\x08\x08\x00"
    r = rec(b"\x00", True, 18, len(root))
    pvd[156:156 + len(r)] = r
    pvd[881] = 1
    sector, at0 = (2352, 24) if raw else (2048, 0)
    img = bytearray(nxt * sector)
    bcd = lambda v: (v // 10) << 4 | v % 10
    for lba in range(nxt if raw else 0):
        a, fr = lba * 2352, lba + 150
        img[a:a + 12] = b"\x00" + b"\xff" * 10 + b"\x00"
        img[a + 12:a + 16] = bytes([bcd(fr // 75 // 60), bcd(fr // 75 % 60), bcd(fr % 75), 2])
        img[a + 16:a + 24] = bytes([0, 0, 8, 0, 0, 0, 8, 0])
    def put(lba, data):
        for k in range(0, len(data), 2048):
            a = (lba + k // 2048) * sector + at0
            img[a:a + len(data[k:k + 2048])] = data[k:k + 2048]
    put(16, pvd)
    put(17, b"\xffCD001\x01")
    put(18, root)
    for lba, data in files:
        put(lba, data)
    return bytes(img)
put("Ps1.bin", iso(True, b"PLAYSTATION", [
    (b"SYSTEM.CNF;1", b"BOOT = cdrom:\\SLUS_000.01;1\r\nTCB = 4\r\nEVENT = 10\r\nSTACK = 801FFFF0\r\n"),
    (b"SLUS_000.01;1", b"PS-X EXEridge")]))
put("Ps2.iso", iso(False, b"PLAYSTATION", [
    (b"SYSTEM.CNF;1", b"BOOT2 = cdrom0:\\SLUS_200.01;1\r\nVER = 1.00\r\nVMODE = NTSC\r\n"),
    (b"SLUS_200.01;1", b"\x7fELFgt3")]))
PY
}

check_signature() {
    local stick vid mp drive out size ps1 ps2 s job before added id sys file
    echo "--- signature: disc images filed by their signature (RUY-1899, ADR-048 A18; RUY-1900, A19)"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    stick="$(import_stick)"
    if [ -n "$stick" ]; then vid="${stick%% *}"; mp="${stick#* }"; drive="$mp/ruya-roms-signature"
    else echo "    no stick in $media: the drive is a folder of $work"; drive="$work/signature-drive"; fi
    rm -rf "$drive"; mkdir -p "$drive" && chmod 0755 "$drive"
    [ -n "$stick" ] || chmod 0755 "$work"
    signature_drive "$drive" || { bad "cannot write the synthetic discs at $drive"; rm -rf "$drive"; return; }
    sync
    size="$(wc -c < "$drive/Signed.iso" | tr -d ' \r')"
    ps1="$(wc -c < "$drive/Ps1.bin" | tr -d ' \r')"
    ps2="$(wc -c < "$drive/Ps2.iso" | tr -d ' \r')"
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romscan "$drive" 2>&1 | tr -d '\r')"
    echo "$out" | grep -E '^(SCANENTRY|PROBLEM|SCANDONE|FAILED|REFUSED|EOF)' | sed 's/^/    /'
    expect "the helper's scan files the synthetic xiso as xbox by its signature" "$out" "^SCANENTRY file group=xbox members=1 discs=1 unchecked=0 bytes=$size names=Signed\.iso\$"
    expect "the helper's scan files the synthetic PlayStation .bin as psx by its iso9660 lookup" "$out" "^SCANENTRY file group=psx members=1 discs=1 unchecked=0 bytes=$ps1 names=Ps1\.bin\$"
    expect "the helper's scan files the synthetic PS2 .iso as ps2 by its iso9660 lookup" "$out" "^SCANENTRY file group=ps2 members=1 discs=1 unchecked=0 bytes=$ps2 names=Ps2\.iso\$"
    expect "the scan ends with three files and no problem" "$out" '^SCANDONE files=3 folders=[0-9]+ not_games=0 incomplete=0 problems=0$'
    if [ -z "$stick" ]; then
        echo "SKIP: the import over the bus needs a mounted removable volume in $media (see the header, import)"
        rm -rf "$drive"; return
    fi
    s="$(scan_as_shell "$vid")"
    if [ -n "$s" ]; then pass "ruya-shell's Scan answers ok and a scan id ($s)"; else bad "ruya-shell's Scan: '$(shell_call Scan s "$vid")'"; fi
    out="$(scan_wait "$s")"
    echo "$out" | sed 's/^/    /'
    expect "the scan's rows are ps2, psx and xbox, with each disc's bytes" "$(echo "$out" | grep '^SYSTEM' | sort | tr '\n' ' ')" \
        "^SYSTEM ps2 1 0 $ps2 0 SYSTEM psx 1 0 $ps1 0 SYSTEM xbox 1 0 $size 0 \$"
    before="$(index_entries)"
    out="$(shell_call Import 'ssa{sv}' "$vid" check 2 scan s "$s" systems as 3 xbox psx ps2)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    if [ -n "$job" ]; then pass "Import of the scan with systems [xbox, psx, ps2] answers ok and a job id"; else bad "Import of the scan with systems [xbox, psx, ps2]: '$out'"; fi
    expect "its job finished ok in its last phase (add), with its counts" "$(job_wait "$job")" \
        '^check rom-import finished ok - add no-mine added=3 duplicates=0 not_games=0 problems=0$'
    added="$(index_entries | grep -vxF -f <(echo "$before"))"
    echo "$added" | sed 's/^/    added: /'
    expect "the index gains exactly the three discs, each under its system" "$(echo "$added" | cut -d' ' -f2- | sort | tr '\n' ';')" \
        '^ps2 Ps2\.iso;psx Ps1\.bin;xbox Signed\.iso;$'
    for file in xbox:Signed.iso psx:Ps1.bin ps2:Ps2.iso; do
        sys="${file%%:*}"; file="${file#*:}"
        id="$(echo "$added" | awk -v f="$file" '$3 == f { print $1 }' | head -1)"
        if [ -n "$id" ] && [ -f "$coll/$sys/$id/$file" ]; then pass "$file is in the collection's $sys/<id>/"
        else bad "no $coll/$sys/${id:-<id>}/$file"; fi
    done
    # shellcheck disable=SC2046 # the added ids, split on purpose
    [ -z "$added" ] || call Delete as "$(echo "$added" | wc -l | tr -d ' ')" $(echo "$added" | cut -d' ' -f1) >/dev/null
    rm -rf "$drive"; sync
}

# ntfs_dirty <image>: sets the dirty flag of an NTFS volume, bit 0 of the flags in $VOLUME_INFORMATION (attribute 0x70,
# 10 bytes into its value) of MFT record 3, in the MFT and in its mirror.
ntfs_dirty() {
    python3 -I - "$1" <<'PY'
import struct, sys
with open(sys.argv[1], "r+b") as f:
    boot = f.read(512)
    cluster = struct.unpack_from("<H", boot, 0x0b)[0] * boot[0x0d]
    size, = struct.unpack_from("<b", boot, 0x40)    # a record: clusters, or as a negative number the power of two
    size = 1 << -size if size < 0 else size * cluster
    for table in struct.unpack_from("<QQ", boot, 0x30):
        start = table * cluster + 3 * size
        f.seek(start)
        record = f.read(size)
        if record[:4] != b"FILE":
            sys.exit("no MFT record 3 at %d" % start)
        at, = struct.unpack_from("<H", record, 0x14)
        kind, length = struct.unpack_from("<II", record, at)
        while kind != 0x70:
            if kind == 0xffffffff or length == 0:
                sys.exit("no $VOLUME_INFORMATION in the record at %d" % start)
            at += length
            kind, length = struct.unpack_from("<II", record, at)
        at += struct.unpack_from("<H", record, at + 0x14)[0] + 10
        f.seek(start + at)
        f.write(struct.pack("<H", struct.unpack_from("<H", record, at)[0] | 1))
PY
}
# The disk in RAM of the modes ntfs, room, progress and drive-*.
# ram_disk: the device of the scsi_debug disk, found by its model: the only disk these modes write to.
ram_disk() { lsblk -dnpo NAME,MODEL 2>/dev/null | tr -d '\r' | awk '$2 == "scsi_debug" { print $1; exit }'; }
ram_disk_there() { [ -n "$(ram_disk)" ]; }
# ram_volume: "<volume id> <mounted> <fs_uuid, or -> <mount point>" of the volume labelled $ram_label, or nothing.
ram_volume() {
    busctl --system --json=short call org.ruyaos.Devices1 /org/ruyaos/Devices1 org.ruyaos.Devices1.Storage ListVolumes 2>/dev/null | bus_json '
import json, sys
try:
    volumes = json.load(sys.stdin)["data"][0]
except (ValueError, KeyError, IndexError):
    sys.exit(0)
for v in volumes:
    get = lambda k: v.get(k, {}).get("data")
    if get("label") == sys.argv[1]:
        print(get("id"), get("mounted"), get("fs_uuid") or "-", get("mount_point"))
        break
' "$ram_label"
}
ram_listed() { [ -n "$(ram_volume)" ]; }
ram_unlisted() { ! ram_listed; }
# ram_name <kind>: the volume's file system in words; ram_format <kind> <image>: such a volume is made in the image.
ram_name() { case "$1" in exfat) echo exFAT ;; saved) echo saved ;; vfat) echo FAT ;; *) echo "$1 NTFS" ;; esac; }
ram_format() {
    case "$1" in
    exfat) mkfs.exfat -L "$ram_label" "$2" ;;
    vfat) mkfs.vfat -n "$ram_label" "$2" ;;
    saved) cp "$ram_saved" "$2" ;;
    *) mkntfs -F -Q -q -L "$ram_label" "$2" ;;
    esac >/dev/null 2>&1
}
# ram_closed: no process has the disk open (ntfs-3g writes the last of a volume after umount returned).
ram_closed() { [ -z "$(find "$proc"/[0-9]*/fd -lname "$(ram_disk)" 2>/dev/null | head -1)" ]; }
# ram_umount: the disk is mounted nowhere, when it was; ram_unmounted: and what was on it is all on it.
ram_umount() {
    local disk
    disk="$(ram_disk)"
    [ -z "$disk" ] || ! findmnt -n "$disk" >/dev/null 2>&1 || wait_for "$roms_wait" umount "$disk"
}
ram_unmounted() { ram_umount && wait_for "$roms_wait" ram_closed; }
# ram_save: the volume, unmounted, is kept for a later ram_plug saved: the same drive plugged in again.
ram_save() { ram_unmounted && dd if="$(ram_disk)" of="$ram_saved" bs=1M 2>/dev/null; }
# ram_plug <clean|dirty|exfat|vfat|saved> [<MiB>, default 64]: a blank removable disk appears, then a volume on it (NTFS, clean or
# with its dirty flag set, the file system named, or the one ram_save kept), written whole so that Devices1 sees it for the first time in the
# state it is to have.
ram_plug() {
    local img="$work/ram-disk.img" disk mib="${2:-64}"
    if ram_disk_there; then bad "a scsi_debug disk is there already"; return 1; fi
    mkdir -p "$work" && rm -f "$img" && truncate -s "${mib}M" "$img" && ram_format "$1" "$img" \
        || { bad "cannot make a $(ram_name "$1") image at $img"; return 1; }
    [ "$1" != dirty ] || ntfs_dirty "$img" || { bad "cannot set the volume's dirty flag"; return 1; }
    ram_loaded=1
    modprobe scsi_debug dev_size_mb="$mib" removable=1 || { ram_loaded=0; bad "scsi_debug made no disk: the module does not load"; return 1; }
    wait_for "$roms_wait" ram_disk_there || { bad "scsi_debug made no disk"; return 1; }
    disk="$(ram_disk)"
    dd if="$img" of="$disk" bs=1M conv=fsync 2>/dev/null || { bad "cannot write the volume to $disk"; return 1; }
    rm -f "$img"
}
# ram_module_off: scsi_debug is unloaded; else false, and why in ram_held (also true, with ram_held set, on a host
# fake's "withheld:").
ram_module_off() {
    ram_held="$(modprobe -r scsi_debug 2>&1)" && { ram_held=""; return 0; }
    ram_held="${ram_held:-modprobe -r failed}"
    [[ "$ram_held" == withheld:* ]]
}
# ram_holders <disk>: who has it open or still sees it mounted (its own mount namespace), at most five, on one line.
ram_holders() {
    local p who
    who="$(for p in "$proc"/[0-9]*; do
        if [ -n "$(find "$p/fd" -lname "$1" 2>/dev/null | head -1)" ]; then echo "$(cat "$p/comm" 2>/dev/null) (${p##*/}) has it open"
        elif grep -qF -- " $1 " "$p/mountinfo" 2>/dev/null; then echo "$(cat "$p/comm" 2>/dev/null) (${p##*/}) has it mounted"; fi
    done | head -5 | paste -sd, | sed 's/,/, /g')"
    echo "${who:-no process has it open or mounted}"
}
# ram_unplug: the drive goes, with what is on it; nothing when the mode made none.
ram_unplug() {
    local disk
    [ "$ram_loaded" = 1 ] || return 0
    rm -f "$work/ram-disk.img"
    disk="$(ram_disk)"
    ram_umount
    udevadm settle 2>/dev/null   # udev may still read the disk, which keeps the module in use
    # umount returns before ntfs-3g has closed the disk, and the module is in use until then.
    wait_for "$roms_wait" ram_module_off
    [ -z "$ram_held" ] || { bad "scsi_debug stays loaded ($ram_held); ${disk:-its disk}: $(ram_holders "${disk:-/dev/none}")"; return 1; }
    ram_loaded=0
    # Devices1 lists it, unmounted, until it has heard of its going: the next volume of this label must not be taken for it.
    wait_for "$roms_wait" ram_unlisted || { bad "Devices1 still lists the volume that went: '$(ram_volume)'"; return 1; }
}

# ram_ready <kind> [<MiB>]: such a volume (ram_plug) plugged in and listed mounted, its id in ram_vid, its fs_uuid in ram_uuid and its mount point in ram_mp;
# else a FAIL line, and the drive is gone again.
ram_ready() {
    ram_plug "$1" "${2:-64}" && ram_mounted "$1"
}
# ram_mounted <kind>: ram_ready's second half, the disk being there.
ram_mounted() {
    local kind="$1" mounted_as
    wait_for "$roms_wait" ram_listed
    read -r ram_vid mounted_as ram_uuid ram_mp < <(ram_volume)
    # Devices1 mounts a volume before it lists it: one listed unmounted stays so.
    if [ "${mounted_as:-}" = True ]; then pass "the $(ram_name "$kind") volume is mounted at $ram_mp"
    else bad "Devices1 does not list the $(ram_name "$kind") volume mounted: '$(ram_volume)'"; ram_unplug; return 1; fi
    # The label alone could name a player's own drive: nothing is written to any disk but the mode's.
    if [ "$(findmnt -n -o SOURCE "$ram_mp" | tr -d '\r')" = "$(ram_disk)" ]; then pass "the $kind volume is on the check's own disk"
    else bad "the volume labelled $ram_label at $ram_mp is not on the check's own disk; nothing is written to it"; ram_unplug; return 1; fi
}

# ntfs_volume_imports clean|dirty: such a volume's game is scanned and imported; false when the mode cannot go on.
ntfs_volume_imports() {
    local kind="$1" vid mp s out before job added
    ram_ready "$kind" || return 1
    vid="$ram_vid"; mp="$ram_mp"
    expect "the $kind volume is a fuseblk mount" "$(findmnt -n -o FSTYPE "$mp")" '^fuseblk$'
    { mkdir -p "$mp/ruya-roms-ntfs" && printf '%0256d' 0 > "$mp/ruya-roms-ntfs/Ruya.nes"; } || bad "cannot write the game onto $mp"
    sync
    s="$(scan_as_shell "$vid")"
    if [ -n "$s" ]; then pass "ruya-shell's Scan of the $kind volume answers ok and a scan id ($s)"
    else bad "ruya-shell's Scan of the $kind volume: '$(shell_call Scan s "$vid")'"; ram_unplug; return; fi
    expect "the scan of the $kind volume lists its game" "$(scan_wait "$s" | grep '^SYSTEM' | tr '\n' ' ')" '^SYSTEM nes 1 0 256 0 $'
    before="$(index_entries)"
    out="$(shell_call Import 'ssa{sv}' "$vid" check 2 scan s "$s" systems as 1 nes)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    expect "the import from the $kind volume finished ok with the game added" "$(job_wait "$job")" \
        '^check rom-import finished ok - add no-mine added=1 duplicates=0 not_games=0 problems=0$'
    added="$(index_entries | grep -vxF -f <(echo "$before"))"
    expect "the $kind volume's game is in the index under nes" "$(echo "$added" | cut -d' ' -f2- | tr '\n' ';')" '^nes Ruya\.nes;$'
    # shellcheck disable=SC2046 # the added ids, split on purpose
    [ -z "$added" ] || call Delete as "$(echo "$added" | wc -l | tr -d ' ')" $(echo "$added" | cut -d' ' -f1) >/dev/null
    ram_unplug
}

check_ntfs() {
    echo "--- ntfs: an NTFS drive, mounted by ntfs-3g (RUY-2203)"
    ntfs_volume_imports clean || { bad "the dirty volume was not tried: the clean one stopped the mode"; return; }
    ntfs_volume_imports dirty
}

# room: the MiB used on the collection's file system, and whether the mover fills a set folder of $sys now (hidden until
# the set is whole).
used_mib() { df -BM --output=used "$coll" | tail -1 | tr -dc '0-9'; }
filing() { compgen -G "$coll/$sys/.??*" >/dev/null; }
# room_watch: the most used MiB seen while a set was filed, in $work/room-peak, until $work/room-stop is there.
room_watch() {
    local peak=0 used
    while [ ! -e "$work/room-stop" ] && kill -0 $$ 2>/dev/null; do
        if filing; then used="$(used_mib)"; [ "${used:-0}" -le "$peak" ] || peak="$used"; else sleep 0.02; fi
    done
    echo "$peak" > "$work/room-peak"
}
# $room_writer <staging folder> <collection's system folder> <name> <size> <stop file> <mark> <the check's pid>: holds the
# first staged file open from the moment it is there, writes the mark into its middle when the hidden set folder's <name>
# has all its bytes (the clone is done) and prints "written" when the staged file has it; nothing once the stop file is
# there or the check is gone.
room_mark=RUYA-2204
room_writer='
import glob, os, sys, time
stage, folder, name, size, stop, mark, check = sys.argv[1:]
size, mark, check = int(size), mark.encode(), int(check)
def over():
    try:
        os.kill(check, 0)
    except ProcessLookupError:
        return True
    return os.path.exists(stop)
def wait(what):
    while not over():
        got = what()
        if got:
            return got
        time.sleep(0.002)
    sys.exit(0)
def held():
    for p in glob.glob(os.path.join(stage, "*", "[0-9]*")):
        try:
            return open(p, "r+b", buffering=0)
        except FileNotFoundError:
            pass
def filed():
    for p in glob.glob(os.path.join(folder, ".??*", name)):
        try:
            return os.path.getsize(p) == size
        except FileNotFoundError:
            pass
f = wait(held)
wait(filed)
os.pwrite(f.fileno(), mark, size // 2)
os.fsync(f.fileno())
if os.pread(f.fileno(), len(mark), size // 2) == mark:
    print("written")
'
check_room() {
    local mib=1024 margin=384 s out start before job added watch writer peak filed
    echo "--- room: how much /var an import of a $mib MiB game needs (RUY-2204)"
    if [ "$(df -BM --output=avail "$coll" | tail -1 | tr -dc '0-9')" -lt $((3 * mib + 2 * margin)) ]; then
        bad "less than $((3 * mib + 2 * margin)) MiB free for the collection"; return; fi
    ram_ready clean || return
    { mkdir -p "$ram_mp/ruya-roms-room" && truncate -s "${mib}M" "$ram_mp/ruya-roms-room/Big.nes"; } || bad "cannot write the game onto $ram_mp"
    sync
    s="$(scan_as_shell "$ram_vid")"
    expect "the scan's row says the room its import needs" "$(scan_wait "$s" | grep '^ROOM')" "^ROOM nes $((mib * 1048576))\$"
    start="$(index_entries)"
    before="$(used_mib)"
    rm -f "$work/room-stop" "$work/room-peak"
    room_watch & watch=$!
    python3 -I -c "$room_writer" "$romstage" "$coll/$sys" Big.nes $((mib * 1048576)) "$work/room-stop" "$room_mark" $$ > "$work/room-writer" & writer=$!
    out="$(shell_call Import 'ssa{sv}' "$ram_vid" check 2 scan s "$s" systems as 1 nes)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    expect "the import of the big game finished ok" "$(job_wait "$job")" \
        '^check rom-import finished ok - add no-mine added=1 duplicates=0 not_games=0 problems=0$'
    : > "$work/room-stop"; wait "$watch" "$writer"
    peak="$(cat "$work/room-peak")"; rm -f "$work/room-stop" "$work/room-peak"
    if [ "$peak" = 0 ]; then bad "the mover was never seen filing the game: nothing is measured"
    elif [ $((peak - before)) -le $((mib + margin)) ]; then pass "while the game was filed /var used $((peak - before)) MiB more: one copy"
    else bad "while the game was filed /var used $((peak - before)) MiB more, want at most $((mib + margin)): a second copy"; fi
    added="$(index_entries | grep -vxF -f <(echo "$start"))"
    filed="$coll/$sys/$(echo "$added" | cut -d' ' -f1)/Big.nes"
    if [ "$(cat "$work/room-writer")" != written ]; then bad "nobody wrote into the staged game while it was filed: nothing is proven"
    elif [ "$(wc -c 2>/dev/null < "$filed")" != $((mib * 1048576)) ]; then bad "the filed game is not at $filed, whole"
    elif [ "$(tail -c +$((mib * 524288 + 1)) "$filed" | head -c ${#room_mark} | tr -d '\0' | wc -c)" = 0 ]; then
        pass "a writer that held the staged game open changed nothing in the filed one"
    else bad "what a writer put into the staged game is in the filed one"; fi
    rm -f "$work/room-writer"
    # shellcheck disable=SC2046 # the added ids, split on purpose
    [ -z "$added" ] || call Delete as "$(echo "$added" | wc -l | tr -d ' ')" $(echo "$added" | cut -d' ' -f1) >/dev/null
    ram_unplug
}

# $progress_of <job>, a monitor's JobChanged on stdin: "<bytes_done> <bytes_total> <percent> <rate_bps> <eta_s>" for each
# of the job while it runs in `copy`, and "JOB <owner> <id> <state> <status>" for its last one.
progress_of='
import json, sys
for line in sys.stdin:
    try:
        m = json.loads(line)
    except ValueError:
        continue
    data = m.get("payload", {}).get("data", [])
    if m.get("member") != "JobChanged" or len(data) != 2:
        continue
    get = lambda k: data[1].get(k, {}).get("data", "-")
    if get("id") != sys.argv[1]:
        continue
    if get("state") == "finished":
        print("JOB", data[0], get("id"), get("state"), get("status"))
    elif get("phase") == "copy":
        print(*(get(k) for k in ("bytes_done", "bytes_total", "percent", "rate_bps", "eta_s")))
'
# slow_disk [ns]: every command of the scsi_debug disk takes that long (30 ms) from now on. The module refuses it (EBUSY) while a command
# is under way, so it is tried until it is taken.
slow_disk() { { echo "${1:-30000000}" > "$scsi_debug_dir/ndelay"; } 2>/dev/null; }
check_progress() {
    # The service refuses what would leave less than its reserve (ruya_ids::ROM_RESERVE_BYTES, 2 GiB); 128 MiB for the
    # clone and the index.
    local reserve=2048 size=$((progress_mib * 1048576)) need=$((2048 + progress_mib + 128)) dir s out job mon signals rows rising added began took free
    echo "--- progress: a $progress_mib MiB game from a slow drive says how far it is (RUY-1877)"
    free="$(df -BM --output=avail "$coll" | tail -1 | tr -dc '0-9')"
    if [ "$free" -lt "$need" ]; then
        bad "$free MiB free for the collection, $need MiB needed: the game's $progress_mib above the $reserve the service keeps free"; return; fi
    ram_ready clean $((progress_mib + 48)) || return
    dir="$ram_mp/ruya-roms-progress"
    { mkdir -p "$dir" && head -c "$size" /dev/urandom > "$dir/Slow.nes"; } || { bad "cannot write the game onto $ram_mp"; ram_unplug; return; }
    sync
    s="$(scan_as_shell "$ram_vid")"
    expect "the scan lists the game with its size" "$(scan_wait "$s" | grep '^SYSTEM')" "^SYSTEM nes 1 0 $size 0\$"
    wait_for "$roms_wait" slow_disk
    if [ "$(cat "$scsi_debug_dir/ndelay" 2>/dev/null)" = 30000000 ]; then pass "the drive is slowed"; else bad "the drive is not slowed: $scsi_debug_dir/ndelay"; fi
    echo 3 > "$drop_caches"
    signals="$work/progress-signals"
    busctl --system monitor --json=short --match "type='signal',sender='$dest',path='$opath',member='JobChanged'" > "$signals" 2>&1 &
    mon=$!
    sleep "$mon_pause"
    began=$SECONDS
    out="$(shell_call Import 'ssa{sv}' "$ram_vid" check 2 scan s "$s" systems as 1 nes)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    expect "the slow import finished ok" "$(job_wait "$job")" \
        '^check rom-import finished ok - add no-mine added=1 duplicates=0 not_games=0 problems=0$'
    took=$((SECONDS - began))
    [ -z "$job" ] || wait_for "$roms_wait" signals_have "$signals" "$progress_of" "JOB [^ ]+ $job finished [^ ]+" "$job"
    kill "$mon" 2>/dev/null; wait "$mon" 2>/dev/null
    rows="$(bus_json "$progress_of" "$job" < "$signals" | grep -v '^JOB')"
    echo "    $took s; bytes_done, bytes_total, percent, rate_bps, eta_s:"
    echo "$rows" | sed 's/^/    /'
    rising="$(echo "$rows" | awk -v all="$size" '$1 > last + 0 && $1 < all { n++; last = $1 } END { print n + 0 }')"
    if [ "$rising" -gt 2 ]; then pass "its bytes rose $rising times before they were all there"; else bad "its bytes rose $rising times before they were all there, want more than two"; fi
    if [ -n "$rows" ] && [ -z "$(echo "$rows" | awk '$1 + 0 < last + 0; { last = $1 }')" ]; then pass "they never fell back"; else bad "they fell back, or there were none"; fi
    if [ -n "$rows" ] && [ -z "$(echo "$rows" | awk -v all="$size" '$2 != all')" ]; then pass "the total was the game's size from the first signal to the last"
    else bad "the total was not the game's size ($size) all the time"; fi
    if [ -n "$rows" ] && [ -z "$(echo "$rows" | awk '{ p = int($1 * 100 / $2); if (p > 99) p = 99 } $3 != p')" ]; then pass "the percent is the share of the bytes"
    else bad "the percent is not the share of the bytes"; fi
    if [ -n "$(echo "$rows" | awk '$4 > 0 && $5 > 0')" ]; then pass "a rate and a time left were told"; else bad "no signal had a rate and a time left"; fi
    added="$(index_entries | awk '$3 == "Slow.nes" { print $1 }')"
    # shellcheck disable=SC2086 # the added ids, split on purpose
    [ -z "$added" ] || call Delete as "$(echo "$added" | wc -l | tr -d ' ')" $added >/dev/null
    rm -f "$signals"
    ram_unplug
}

# scan over the bus (RUY-1745, ADR-048 A16): GameData1.Scan of the BLANK stick `import` uses (header, scan).
check_scan_bus() {
    local stick vid mp dir out before after mon signals s1 s2 s3 s4 n src cue_bytes want i job added since
    echo "--- scan over the bus: GameData1.Scan of a USB stick (RUY-1745)"
    platform_denied "${scan_members[@]}"
    stick="$(import_stick)"
    if [ -z "$stick" ]; then
        echo "SKIP: Devices1 lists no mounted removable volume in $media (attach a blank USB stick: see the header, import)"
        return
    fi
    vid="${stick%% *}"; mp="${stick#* }"
    dir="$mp/ruya-roms-check"
    rm -rf "$dir"; mkdir -p "$dir"
    scan_drive "$dir" || { bad "cannot write the scan's drive onto the stick at $mp"; rm -rf "$dir"; return; }
    sync
    # The collection holds one nes entry: dup.nes, 64 bytes, as on the stick.
    backup_index
    entry "$coll" "$sc_dup" || { bad "cannot plant the collection's entry"; rm -rf "$dir"; return; }
    head -c 64 /dev/urandom > "$coll/$sys/$sc_dup/dup.nes"
    chown "$gd_user:$gd_user" "$coll/$sys/$sc_dup/dup.nes"; chmod 0644 "$coll/$sys/$sc_dup/dup.nes"
    write_index "$coll" "$sc_dup:dup.nes" || { bad "cannot write $index"; rm -rf "$dir"; return; }
    chown "$gd_user:$gd_user" "$index"; chmod 0600 "$index"
    restart_unit || { bad "$unit did not answer after the restart"; rm -rf "$dir"; return; }
    signals="$work/scan-signals"
    busctl --system monitor --json=short --match "type='signal',sender='$dest',path='$opath',member='ScanFinished'" > "$signals" 2>&1 &
    mon=$!
    sleep "$mon_pause"
    before="$(gamedata_writes)"
    s1="$(scan_as_shell "$vid")"
    if [ -n "$s1" ]; then pass "ruya-shell's Scan answers ok and a scan id ($s1)"; else bad "ruya-shell's Scan: '$(shell_call Scan s "$vid")'"; fi
    out="$(scan_wait "$s1")"
    echo "$out" | sed 's/^/    /'
    after="$(gamedata_writes)"
    cue_bytes=$(( $(wc -c < "$dir/cue/Game.cue" | tr -d ' \r') + 3 * 2352 ))
    want="files=13 folders=4 games=4 bytes=$(( 256 + 512 + 128 + cue_bytes )) duplicates=1 not_games=2 incomplete=1 problems=1"
    expect "the scan ended ok with exact counts: 4 games, dup.nes a predicted duplicate, 2 not games, 1 incomplete, 1 problem" "$out" "^STATE ok finished ok - $want\$"
    expect "its rows: nes, snes, gb, then the cue that needs a system (systems.toml's order)" "$(echo "$out" | grep '^SYSTEM' | tr '\n' ' ')" \
        "^SYSTEM nes 1 0 256 0 SYSTEM snes 1 0 512 0 SYSTEM gb 1 0 128 0 SYSTEM - 1 0 $cue_bytes 0 \$"
    expect "the m3u is incomplete, named by its stem and its missing disc" "$out" '^INCOMPLETE Two\|Two \(Disc 2\)\.chd$'
    # RUY-1885 (A16 point 12): the one problem a scan sees, named from the drive's root, never by the mount point.
    expect "the encrypted zip is the one problem, named from the drive's root" "$(echo "$out" | grep '^PROBLEM' | tr '\n' ';')" \
        '^PROBLEM ruya-roms-check/zip/Locked\.zip\|\|unsupported\|unsupported-archive;$'
    if [ "$before" = "$after" ]; then pass "the scan staged nothing and wrote nothing of the collection (no job folder, the same bytes)"
    else bad "the scan changed what gamedata writes: '$(echo "$before" | tr '\n' ' ')' -> '$(echo "$after" | tr '\n' ' ')'"; fi
    s2="$(scan_as_shell "$vid")"
    expect "a second Scan replaces the first: ScanResult of the first is not-found" "$(shell_call ScanResult s "$s1")" '"not-found"'
    scan_wait "$s2" >/dev/null
    # Import of the scan with the gb group alone chosen (A16 point 6): the index gains its gb entry and nothing else.
    before="$(index_entries)"
    out="$(shell_call Import 'ssa{sv}' "$vid" check 2 scan s "$s2" systems as 1 gb)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    if [ -n "$job" ]; then pass "Import of the scan with systems [gb] answers ok and a job id"; else bad "Import of the scan with systems [gb]: '$out'"; fi
    # The gb game; README.txt and cover.jpg; the encrypted zip and the m3u without its disc, whatever was chosen.
    expect "its job finished ok in its last phase (add), with its counts" "$(job_wait "$job")" \
        '^check rom-import finished ok - add no-mine added=1 duplicates=0 not_games=2 problems=2$'
    added="$(index_entries | grep -vxF -f <(echo "$before"))"
    echo "$added" | sed 's/^/    added: /'
    expect "the index gains exactly the gb entry, nothing of the other groups" "$(echo "$added" | cut -d' ' -f2- | tr '\n' ';')" '^gb game\.gb;$'
    # shellcheck disable=SC2046 # the added ids, split on purpose
    [ -z "$added" ] || call Delete as "$(echo "$added" | wc -l | tr -d ' ')" $(echo "$added" | cut -d' ' -f1) >/dev/null
    expect "the import took the scan: ScanResult is not-found" "$(shell_call ScanResult s "$s2")" '"not-found"'
    s3="$(scan_as_shell "$vid")"
    scan_wait "$s3" >/dev/null
    expect "CancelScan of the held scan is ok" "$(shell_call CancelScan s "$s3")" '^s "ok"$'
    expect "a cancelled scan is not-found" "$(shell_call ScanResult s "$s3")" '"not-found"'
    expect "CancelScan of a dropped scan is not-found" "$(shell_call CancelScan s "$s3")" '^s "not-found"$'
    s4="$(scan_as_shell "$vid")"
    scan_wait "$s4" >/dev/null
    rm -rf "$dir"; sync
    # The unplug: the stick unmounted under the service (as root); Devices1 no longer lists it mounted.
    src="$(findmnt -n -o SOURCE,FSTYPE,OPTIONS --target "$mp" 2>&1 | tr -d '\r' | tail -1)"
    since="$(now)"
    if umount "$mp"; then
        # The drop is the event: ScanResult not-found, or the service's "scan <id>: dropped" line.
        wait_for "$imp_wait" scan_dropped "$s4" "$since"
        expect "the unplug drops the held scan: ScanResult is not-found" "$(shell_call ScanResult s "$s4")" '"not-found"'
        # Mounted again as it was (source, file system, options), so Import finds the volume and only the scan is gone.
        # shellcheck disable=SC2086 # source, type and options, split on purpose
        set -- $src
        mkdir -p "$mp"
        if mount -t "$2" -o "$3" "$1" "$mp"; then
            if wait_for "$roms_wait" stick_listed; then pass "the stick is mounted again"; else bad "Devices1 does not list the stick again after the mount"; fi
            expect "Import of the dropped scan is not-found" "$(shell_call Import 'ssa{sv}' "$vid" check 1 scan s "$s4")" '^ss "not-found" ""$'
        else bad "the stick is not mounted again ($src): attach it again before the next run"; fi
    else bad "cannot unmount the stick at $mp (the unplug case)"; fi
    # The last scan's ScanFinished is in the monitor's output before it ends (the ones before it came first).
    [ -z "$s4" ] || wait_for "$roms_wait" signals_have "$signals" "$scan_signals_of" "FINISHED $s4"
    kill "$mon" 2>/dev/null; wait "$mon" 2>/dev/null
    out="$(bus_json "$scan_signals_of" < "$signals")"
    for i in "$s1" "$s2" "$s3" "$s4"; do
        n="$(echo "$out" | grep -cx "FINISHED $i")"
        if [ -n "$i" ] && [ "$n" = 1 ]; then pass "ScanFinished came once for $i"; else bad "ScanFinished came $n times for '$i'"; fi
    done
    rm -f "$signals"
    unplant
}

# The JSON of `busctl --json=short` on stdin, read by python3 (busctl's own text is not split safely); one
# small program per question, its arguments after it.
bus_json() { python3 -I -c "$1" "${@:2}" 2>&1 | tr -d '\r'; }
# import_stick: "<volume id> <mount point>" of the first volume Devices1 lists removable and mounted with its
# mount point one name in the media folder (what GameData1.Import accepts), or nothing.
import_stick() {
    busctl --system --json=short call org.ruyaos.Devices1 /org/ruyaos/Devices1 org.ruyaos.Devices1.Storage ListVolumes 2>/dev/null | bus_json '
import json, os, sys
try:
    volumes = json.load(sys.stdin)["data"][0]
except (ValueError, KeyError, IndexError):
    sys.exit(0)
for v in volumes:
    get = lambda k: v.get(k, {}).get("data")
    mp = get("mount_point") or ""
    if get("removable") and get("mounted") and os.path.dirname(mp) == sys.argv[1] and " " not in (get("id") or "") + mp:
        print(get("id"), mp)
        break
' "$media"
}
stick_listed() { [ -n "$(import_stick)" ]; }
# scan_dropped <scan> <since>: the service no longer holds the scan (ScanResult not-found, or its "scan <id>: dropped" line).
scan_dropped() {
    case "$(shell_call ScanResult s "$1")" in *'"not-found"'*) return 0 ;; esac
    journal_says "$2" "$unit" "scan $1: dropped"
}
# signals_have <file> <program> <extended regex> [<the program's argument>]: a line of what the program reads from a monitor's output matches (the
# whole line), or the output has the fake's "withheld: <such a line>".
signals_have() { grep -qE "^withheld: $3\$" "$1" 2>/dev/null || bus_json "$2" "${@:4}" < "$1" | grep -qE "^$3\$"; }
# $import_job_of <job>, ListJobs' JSON on stdin: "<owner> <kind> <state> <status> <reason> <phase> <mine?>
# added=.. duplicates=.. not_games=.. problems=.." (what the import did, RUY-1960), or nothing.
import_job_of='
import json, sys
try:
    jobs = json.load(sys.stdin)["data"][1]
except (ValueError, KeyError, IndexError):
    sys.exit(0)
for owner, rec in jobs:
    get = lambda k: rec.get(k, {}).get("data", "-")
    if get("id") == sys.argv[1]:
        print(owner, get("kind"), get("state"), get("status") or "-", get("reason") or "-", get("phase"),
              "mine" if "mine" in rec else "no-mine", *("%s=%s" % (k, get(k)) for k in ("added", "duplicates", "not_games", "problems")))
'
# $job_problems_of, JobProblems' JSON on stdin: "STATE <status> <number of records>", then "PROBLEM <file>|<member>|<reason>|<code>"
# per record in its order; nothing when it is no such answer.
job_problems_of='
import json, sys
try:
    status, problems = json.load(sys.stdin)["data"]
except (ValueError, KeyError, TypeError):
    sys.exit(0)
print("STATE", status, len(problems))
for p in problems:
    print("PROBLEM %s" % "|".join(str(p.get(k, {}).get("data")) for k in ("file", "member", "reason", "code")))
'
job_problems() { as ruya-shell busctl --system --json=short call "$dest" "$opath" "$dest" JobProblems s "$1" | bus_json "$job_problems_of"; }
# job_wait <job>: its ListJobs line ($import_job_of) once it finished, or the last one after $imp_wait s (nothing without
# a job).
job_wait() {
    job_state=""
    [ -n "$1" ] || return 0
    wait_for "$imp_wait" job_finished "$1"
    echo "$job_state"
}
job_finished() {
    job_state="$(busctl --system --json=short call "$dest" "$opath" "$dest" ListJobs 2>/dev/null | bus_json "$import_job_of" "$1")"
    case "$job_state" in *" finished "*) return 0 ;; esac
    return 1
}
# The signals busctl monitor wrote (one JSON object a line): "ENTRIES <added ids, space-separated>" per
# EntriesChanged and "JOB <owner> <id> <state> <status>" per JobChanged.
import_signals_of='
import json, sys
for line in sys.stdin:
    try:
        m = json.loads(line)
    except ValueError:
        continue
    data = m.get("payload", {}).get("data", [])
    if m.get("member") == "EntriesChanged" and data:
        print("ENTRIES", " ".join(data[0]))
    elif m.get("member") == "JobChanged" and len(data) == 2:
        rec = data[1]
        print("JOB", data[0], *(rec.get(k, {}).get("data", "-") or "-" for k in ("id", "state", "status")))
'
# ManageList's JSON: "<system or -> <members>" per entry, sorted.
import_entries_of='
import json, sys
try:
    entries = json.load(sys.stdin)["data"][1]
except (ValueError, KeyError, IndexError):
    sys.exit(0)
rows = sorted("%s %d" % (e.get("system", {}).get("data") or "-", len(e.get("members", {}).get("data", []))) for e in entries)
print("\n".join(rows))
'

# import_zipped <volume> <dir>: the sheet's import of one row (ADR-048 A25 point 3, RUY-2060): a zipped cartridge is
# chosen by its system, as the scan showed it, and the loose cartridge of another system is not.
import_zipped() {
    local scan before out job added
    rm -rf "$2"; mkdir -p "$2"
    zipped_drive "$2" || { bad "cannot write the zipped cartridge onto the stick"; return; }
    sync
    scan="$(scan_as_shell "$1")"
    expect "the zipped disc image is the one game the scan could not check" "$(scan_wait "$scan" | grep '^SYSTEM' | tr '\n' ' ')" \
        '^SYSTEM nes 1 0 256 0 SYSTEM gb 1 0 128 0 SYSTEM - 1 0 4096 1 $'
    before="$(index_entries)"
    out="$(shell_call Import 'ssa{sv}' "$1" check 2 scan s "$scan" systems as 1 nes)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    if [ -n "$job" ]; then pass "Import of the scan with systems [nes] answers ok and a job id"; else bad "Import of the scan with systems [nes]: '$out'"; fi
    expect "the zipped import's job finished ok in its last phase (add), with its counts" "$(job_wait "$job")" \
        '^check rom-import finished ok - add no-mine added=1 duplicates=0 not_games=0 problems=0$'
    added="$(index_entries | grep -vxF -f <(echo "$before"))"
    echo "$added" | sed 's/^/    added: /'
    expect "the zipped cartridge is filed under the chosen nes, and nothing else" "$(echo "$added" | cut -d' ' -f2- | tr '\n' ';')" '^nes Zipped\.nes;$'
    # shellcheck disable=SC2046 # the added ids, split on purpose
    [ -z "$added" ] || expect "the zipped cartridge is deleted again" \
        "$(call Delete as "$(echo "$added" | wc -l | tr -d ' ')" $(echo "$added" | cut -d' ' -f1))" '^sas "ok" 1 '
}

# import over the bus (RUY-1384, ADR-048 A11 point 5): GameData1.Import of a USB stick Devices1 lists. Needs a
# mounted, BLANK removable volume (every file on it is imported): in QEMU
# `-drive if=none,id=u,file=stick.img,format=raw -device usb-storage,drive=u` (a vfat or exFAT image) or the
# monitor's drive_add + device_add, on the Dell a stick plugged in. Without one it says SKIP.
check_import_bus() {
    local stick vid mp dir out job again i state mon signals ids n dump
    echo "--- import over the bus: GameData1.Import of a USB stick (RUY-1384)"
    stick="$(import_stick)"
    if [ -z "$stick" ]; then
        echo "SKIP: Devices1 lists no mounted removable volume in $media (attach a blank USB stick: see the header, import)"
        return
    fi
    vid="${stick%% *}"; mp="${stick#* }"
    expect "ImportAvailable is true with the stick ($vid)" "$(call ImportAvailable)" '^sb "ok" true$'
    expect "an Import with no owner is not-allowed" "$(as ruya-shell busctl --system call "$dest" "$opath" "$dest" Import 'ssa{sv}' "$vid" '' 0)" '^ss "not-allowed" ""$'
    expect "an Import of a volume Devices1 does not list is not-found" \
        "$(as ruya-shell busctl --system call "$dest" "$opath" "$dest" Import 'ssa{sv}' "no-such-volume" check 0)" '^ss "not-found" ""$'
    dir="$mp/ruya-roms-check"
    rm -rf "$dir"; mkdir -p "$dir"
    { import_drive "$dir" nolink && track_sets "$dir" && dump="$(headered_smc "$dir")"; } || { bad "cannot write the fixture onto the stick at $mp"; rm -rf "$dir"; return; }
    sync
    signals="$work/import-signals"
    busctl --system monitor --json=short --match "type='signal',sender='$dest',path='$opath'" > "$signals" 2>&1 &
    mon=$!
    sleep "$mon_pause"
    out="$(as ruya-shell busctl --system call "$dest" "$opath" "$dest" Import 'ssa{sv}' "$vid" check 0)"
    expect "ruya-shell's Import answers ok with a job id" "$out" '^ss "ok" "job-[0-9]+"$'
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    state="$(job_wait "$job")"
    # The job's last signal (JobChanged, finished) is in the monitor's output before it ends; EntriesChanged came before it.
    [ -z "$job" ] || wait_for "$roms_wait" signals_have "$signals" "$import_signals_of" "JOB [^ ]+ $job finished [^ ]+"
    kill "$mon" 2>/dev/null; wait "$mon" 2>/dev/null
    echo "    ListJobs: ${state:-no record of $job}"
    expect "the job finished ok in its last phase (add), its owner kept, no mine (the door's key), seven games added and three problems" "$state" \
        '^check rom-import finished ok - add no-mine added=7 duplicates=0 not_games=0 problems=3$'
    out="$(bus_json "$import_signals_of" < "$signals")"
    echo "$out" | sed 's/^/    /'
    ids="$(echo "$out" | sed -n 's/^ENTRIES //p' | tr ' ' '\n' | grep -E '^[0-9a-f]{32}$' | sort -u | tr '\n' ' ')"
    n="$(echo "$ids" | wc -w | tr -d ' ')"
    if [ "$n" = 7 ]; then pass "EntriesChanged carried the seven new ids"; else bad "EntriesChanged carried $n new ids, want 7: '$ids'"; fi
    expect "JobChanged carried the owner and the final state" "$out" "^JOB check $job finished ok\$"
    if [ "$n" -gt 0 ]; then
        # shellcheck disable=SC2086 # the ids, split on purpose
        out="$(as ruya-platform busctl --system --json=short call "$dest" "$opath" "$dest" ManageList 'a{sv}uu' 1 ids as "$n" $ids 0 500 | bus_json "$import_entries_of")"
        expect "ManageList (as ruya-platform) has the nes and the snes file, the zip's cue set, the cue of three tracks and the m3u of two discs (they need a system), the gdi under dreamcast and the pregap cue under saturn" \
            "$(echo "$out" | tr '\n' ' ')" '^- 2 - 4 - 5 dreamcast 4 nes 1 saturn 3 snes 1 $'
        # shellcheck disable=SC2086
        out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ListEntries 'a{sv}uu' 1 ids as "$n" $ids 0 500)"
        expect "ListEntries (as ruya-platform) lists the nes and the snes file, the gdi and the pregap cue" "$out" '^saa\{sv\} "ok" 4 '
        out="$(as ruya-platform busctl --system call "$dest" "$opath" "$dest" ListEntries 'a{sv}uu' 1 sha1s as 1 "$dump" 0 500)"
        expect "the headered .smc is found by its dump's sha1, its header 512 (ADR-048 A23)" "$out" '^saa\{sv\} "ok" 1 .*"header" u 512( |$)'
    fi
    # What it refused (RUY-1960, ADR-048 A21 point 4), named to the shell alone.
    platform_denied "JobProblems s ${job:-job-1}"
    out="$(job_problems "$job")"
    echo "$out" | sed 's/^/    /'
    expect "JobProblems (as ruya-shell) names the three problems from the drive's root" "$(echo "$out" | sort | tr '\n' ';')" \
        '^PROBLEM ruya-roms-check/cue/Missing\.cue\|\|bad-set\|member-missing;PROBLEM ruya-roms-check/zip/Set\.zip\|\.\./evil\.nes\|bad-name\|unsafe-path;PROBLEM ruya-roms-check/zip/Set\.zip\|inner\.zip\|unsupported\|nested-archive;STATE ok 3;$'
    out="$(busctl --system --json=short call "$dest" "$opath" "$dest" ListJobs 2>&1)"
    if echo "$out" | grep -q 'ruya-roms-check'; then bad "ListJobs names a file of the drive"; else pass "ListJobs names no file of the drive"; fi
    expect "JobProblems of no job is not-found" "$(shell_call JobProblems s job-none)" '^saa\{sv\} "not-found" 0$'
    # The same stick again: every game is there already, the problems are the same.
    out="$(as ruya-shell busctl --system call "$dest" "$opath" "$dest" Import 'ssa{sv}' "$vid" check 0)"
    again="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    expect "a second import of the stick adds nothing and counts seven duplicates" "$(job_wait "$again")" \
        '^check rom-import finished ok - add no-mine added=0 duplicates=7 not_games=0 problems=3$'
    expect "its JobProblems has the three problems first, then the seven duplicates" "$(job_problems "$again" | cut -d'|' -f3 | tr '\n' ' ')" \
        '^STATE ok 10 ((bad-set|bad-name|unsupported) ){3}(duplicate ){7}$'
    if [ -n "$job" ]; then
        expect "CancelJob by another profile, not an admin, is not-allowed" "$(call CancelJob ssb "$job" other false)" '^s "not-allowed"$'
        expect "CancelJob of the finished job by its owner is ok" "$(call CancelJob ssb "$job" check false)" '^s "ok"$'
    fi
    if [ "$n" -gt 0 ]; then
        # shellcheck disable=SC2086
        expect "the imported entries are deleted again" "$(call Delete as "$n" $ids)" "^sas \"ok\" $n "
    fi
    import_zipped "$vid" "$dir"
    rm -rf "$dir" "$signals"
}

# check_access: the drive mounts and the staging folder as the unit's users meet them (RUY-1449).
check_access() {
    local pid acl out props want img mnt job drive_user
    echo "--- access: the shell's mounts and the staging folder (ADR-048 A11.4, A11.5)"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    pid="$(main_pid)"
    drive_user="ruya-shell"
    # The service has its own /var/tmp (PrivateTmp), so its namespace sees the probe only in its RuntimeDirectory.
    install -m 0644 "$here/vm-roms-probe.py" "$gd_run/vm-roms-probe.py" || { bad "cannot copy the probe to $gd_run"; return; }
    gd_probe() { nsenter -t "$pid" -m setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$gd_run/vm-roms-probe.py" "$@"; }
    out="$(stat -c '%a %U %G' "$media" 2>&1 | tr -d '\r')"
    if [ "$out" = "750 root root" ]; then pass "$media is 750 root:root"; else bad "$media is '$out', want 750 root root"; fi
    acl="$(getfacl -cp "$media" 2>&1 | tr -d '\r')"
    for out in "user:$drive_user:r-x" "user:$gd_user:--x"; do
        if echo "$acl" | grep -qxF "$out"; then pass "$media has the ACL entry $out"; else bad "$media lacks the ACL entry $out: '$(echo "$acl" | tr '\n' ' ')'"; fi
    done
    props="$(systemctl show "$unit" -p ReadWritePaths 2>&1 | tr -d '\r')"
    # RUY-1796: and the box art folder; RUY-2233: and the shell's drives.
    want="/var/lib/ruyaos/romstage /var/lib/ruyaos/romart -/run/media/ruya-shell"
    if [ "$(echo "$props" | prop ReadWritePaths)" = "$want" ]; then pass "$unit has ReadWritePaths=$want"; else bad "$unit: '$props', want ReadWritePaths=$want"; fi
    props="$(systemctl show ruya-romimport@check.service -p Group -p SupplementaryGroups 2>&1 | tr -d '\r')"
    if [ "$(echo "$props" | prop Group)" = "$stage_group" ]; then pass "the helper unit has Group=$stage_group"; else bad "the helper unit: '$props', want Group=$stage_group"; fi
    if [ -z "$(echo "$props" | prop SupplementaryGroups)" ]; then pass "the helper unit has no SupplementaryGroups"; else bad "the helper unit has SupplementaryGroups: '$props'"; fi
    # A vfat stick as udisks mounts it for the shell, made here as root: a loop image mounted below the folder.
    img="$work/access-stick.img"; mnt="$media/ruya-check"
    rm -f "$img"; mkdir -p "$work" "$mnt" && chmod 0755 "$work" && truncate -s 8M "$img" && mkfs.vfat -n RUYACHECK "$img" >/dev/null 2>&1         && mount -o loop,nosuid,nodev,noexec,uid=0,gid=0,fmask=0022,dmask=0022 "$img" "$mnt" || { bad "cannot mount the fixture stick at $mnt"; rm -f "$img"; rmdir "$mnt" 2>/dev/null; return; }
    printf 'ruya-check-stick' > "$mnt/good.nes"
    out="$(as "$drive_user" python3 -I "$helpers/vm-roms-probe.py" media-list "$media" | tr -d '\r')"
    expect "ruya-shell lists $media" "$out" '^LIST ok [1-9]'
    out="$(gd_probe media-list "$media" 2>&1 | tr -d '\r')"
    expect "ruya-gamedata cannot list $media (search only)" "$out" '^LIST EACCES$'
    out="$(gd_probe media-open "$mnt" good.nes 2>&1 | tr -d '\r')"
    expect "ruya-gamedata opens the stick's mount_point by path and reads a file on it" "$out" '^OPEN ok ruya-check-stick'
    umount "$mnt"; rmdir "$mnt" 2>/dev/null; rm -f "$img"
    # The staging folder: gamedata makes the job folder, the helper stages into it, gamedata reads and removes it.
    job="$romstage/access-$$"
    out="$(gd_probe stage-job "$job" 2>&1 | tr -d '\r')"
    expect "ruya-gamedata makes a job folder (mkdir, fchmod 0770): 770 $gd_user:$stage_group" "$out" "^JOB ok 770 $gd_user $stage_group\$"
    out="$(setpriv --reuid="$imp_user" --regid="$stage_group" --clear-groups -- python3 -I "$helpers/vm-roms-probe.py" stage-write "$job" 1 2>&1 | tr -d '\r')"
    expect "a file written as the helper (primary group $stage_group, umask 0027) is 640 $imp_user:$stage_group" "$out" "^WROTE 640 $imp_user $stage_group\$"
    out="$(gd_probe stage-read "$job" 1 2>&1 | tr -d '\r')"
    expect "ruya-gamedata reads the staged file" "$out" '^READ ok 6$'
    expect "and removes the job folder" "$out" '^REMOVED ok$'
    rm -rf "${job:?}" "$gd_run/vm-roms-probe.py"
}

# drive-access (RUY-2233, ADR-048 A42.3).
# gd_running <probe role> <argument>...: the probe as the running service meets the drives: its mount namespace, its uid and
# the groups its process has (not what the user database says now). The probe's copy goes with the unit's RuntimeDirectory.
gd_running() {
    local pid groups
    pid="$(main_pid)"
    groups="$(groups_of "$pid")"
    install -m 0644 "$here/vm-roms-probe.py" "$gd_run/vm-roms-probe.py" || return
    nsenter -t "$pid" -m setpriv --reuid="$gd_user" --regid="$gd_user" --groups "$groups" -- python3 -I "$gd_run/vm-roms-probe.py" "$@" 2>&1 | tr -d '\r'
    rm -f "$gd_run/vm-roms-probe.py"
}
# groups_of <pid>: the supplementary gids of a running process, with commas.
groups_of() { sed -n 's/^Groups:[[:space:]]*//p' "$proc/$1/status" 2>/dev/null | tr -d '\r' | xargs | tr ' ' ','; }

# drive_written <kind> <when>: the running service changes the drive's folders, and only them.
drive_written() {
    local out
    out="$(gd_running drive-write "$ram_mp")"
    expect "$2, $gd_user makes a folder on the $(ram_name "$1") volume: 775 $drive_owner" "$out" "^FOLDER 775 $drive_owner\$"
    expect "$2, it makes and renames a file there: 644 $drive_owner" "$out" "^FILE 644 $drive_owner\$"
    expect "$2, it cannot open that file for writing again" "$out" '^REOPEN EACCES$'
    expect "$2, it removes both" "$out" '^REMOVED ok$'
}

# drive_volume <kind>: one volume, from plugged in to gone.
drive_volume() {
    local kind="$1" name out opts opt uuid who dir
    name="$(ram_name "$kind")"
    ram_ready "$kind" || return
    uuid="$(blkid -o value -s UUID "$(ram_disk)" 2>/dev/null | tr -d '\r')"
    if [ -n "$uuid" ] && [ "$ram_uuid" = "$uuid" ]; then pass "ListVolumes has the $name volume's fs_uuid $uuid"
    else bad "ListVolumes has the fs_uuid '$ram_uuid' for the $name volume, blkid '$uuid'"; fi
    opts=",$(findmnt -n -o OPTIONS "$ram_mp" | tr -d '\r'),"
    for opt in nosuid nodev noexec; do
        case "$opts" in *",$opt,"*) pass "the $name volume is mounted $opt" ;; *) bad "the $name volume is not mounted $opt: '$opts'" ;; esac
    done
    out="$(stat -c '%a %U %G' "$ram_mp" 2>&1 | tr -d '\r')"
    if [ "$out" = "775 $drive_owner" ]; then pass "the $name volume's folder is 775 $drive_owner"; else bad "the $name volume's folder is '$out', want 775 $drive_owner"; fi
    # The game of the fd rule's part, which ruya-shell writes as the player's drive would have it.
    dir="$ram_mp/ruya-roms-drive"
    as ruya-shell sh -c 'umask 022; mkdir -p "$1" && printf ruya-check-drive > "$1/drive.nes"' sh "$dir/$sys/$dr_one" || bad "ruya-shell cannot write to the $name volume"
    out="$(stat -c '%a %U %G' "$dir/$sys/$dr_one/drive.nes" 2>&1 | tr -d '\r')"
    if [ "$out" = "644 $drive_owner" ]; then pass "a file ruya-shell writes there is 644 $drive_owner"; else bad "a file ruya-shell writes on the $name volume is '$out', want 644 $drive_owner"; fi
    drive_written "$kind" "plugged in while the service runs"
    for who in "$imp_user:$stage_group" "$profile_uid:$profile_uid"; do
        expect "with the $name volume's folder in hand ${who%:*} reads and changes nothing" \
            "$(probe drive-refuses "${who%:*}" "${who#*:}" "$dir/$sys/$dr_one" drive.nes | tr -d '\r')" "^HANDED mkdir=EACCES create=EACCES write=EACCES unlink=EACCES read=ok b'ruya-check-drive'\$"
    done
    backup_index
    if write_index "$dir" "$dr_one:drive.nes" && chown "$gd_user:$gd_user" "$index" && chmod 0600 "$index" && restart_unit; then
        drive_written "$kind" "plugged in before the service started"
        if mount --bind "$dir" "$coll"; then
            mounted=1
            out="$(probe gd-open "$dr_one" nobody)"
            expect "the fd rule accepts a file of the $name volume" "$out" '^OPEN status=ok members=1 fds=1'
            expect "its fd does not reopen for writing as nobody" "$out" '^REOPEN drive.nes as nobody O_RDWR: EACCES'
            umount "$coll" && mounted=0
        else bad "cannot mount the $name volume's folder on $coll"; fi
    else bad "$unit did not answer after the restart with the $name volume in"; fi
    unplant
}

check_drive_access() {
    local members gid kind
    drive_owner="ruya-shell $media_group"
    echo "--- drive-access: the drives ruya-gamedata may write to (ADR-048 A42.3, RUY-2233)"
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    members="$(getent group "$media_group" | tr -d '\r' | cut -d: -f4 | tr ',' '\n' | sort | paste -sd,)"
    if [ "$members" = "$gd_user,ruya-shell" ]; then pass "$media_group has the members $gd_user and ruya-shell alone"; else bad "$media_group has the members '$members', want $gd_user,ruya-shell"; fi
    gid="$(getent group "$media_group" | cut -d: -f3 | tr -d '\r')"
    case ",$(groups_of "$(main_pid)")," in
    *",${gid:-none},"*) pass "the running service has the group $media_group" ;;
    *) bad "the running service's groups are '$(groups_of "$(main_pid)")', without $media_group (${gid:-no such group})" ;;
    esac
    for kind in exfat clean vfat; do drive_volume "$kind"; done
}

# drive-attach (RUY-2234, ADR-048 A42).
# drive_marked: the console's folder on the drive with its marker, as a console lays it out; drive_home: and the game $dr_one.
drive_marked() {
    as ruya-shell sh -c 'umask 022; mkdir -p "$1" && printf "{\"version\": 1, \"id\": \"%s\"}" "$2" > "$1/ruyaos-location.json"' \
        sh "$ram_mp/RuyaOS/ROMs" "$dr_place" || { bad "ruya-shell cannot write to the volume at $ram_mp"; return 1; }
}
drive_home() {
    drive_marked || return 1
    as ruya-shell sh -c 'umask 022; mkdir -p "$1/$2" && printf ruya-check-drive > "$1/$2/drive.nes"' \
        sh "$ram_mp/RuyaOS/ROMs" "$sys/$dr_one" || { bad "ruya-shell cannot write to the volume at $ram_mp"; return 1; }
}
# drive_index [internal]: the planted index has the location $dr_place, on the drive with the UUID $ram_uuid, and every entry is
# there (or in the console).
drive_index() {
    python3 -I - "$index" "$dr_place" "$ram_uuid" "${1:-$dr_place}" <<'PY'
import json, sys
path, place, fs_uuid, at = sys.argv[1:]
doc = json.load(open(path, encoding="utf-8"))
doc["locations"] = [{"id": place, "name": "check drive", "fs_uuid": fs_uuid}]
for e in doc["entries"] if at == place else []:
    e["location"] = place
json.dump(doc, open(path, "w", encoding="utf-8"))
PY
}
# $drive_location_of <id>, ListLocations' JSON on stdin: "present=.. read_only=.. entries=.. free=yes|no size=yes|no".
drive_location_of='
import json, sys
try:
    locations = json.load(sys.stdin)["data"][1]
except (ValueError, KeyError, IndexError):
    sys.exit(0)
for l in locations:
    get = lambda k: l.get(k, {}).get("data")
    if get("id") == sys.argv[1]:
        print("present=%s read_only=%s entries=%s free=%s size=%s" % (get("present"), get("read_only"), get("entries"), *("yes" if get(k) else "no" for k in ("free", "size"))))
'
drive_location() { busctl --system --json=short call "$dest" "$opath" "$dest" ListLocations 2>/dev/null | bus_json "$drive_location_of" "$dr_place"; }
drive_game() { call ManageList 'a{sv}uu' 1 ids as 1 "$dr_one" 0 1; }
drive_game_is() { drive_game | grep -q "^[^w].*\"available\" b $1"; }
# (or the fake's "withheld: <the answer>", which ends the wait)
drive_game_said() { drive_game_is "$1" || drive_game | grep -q "^withheld: .*\"available\" b $1"; }
# $drive_signals_of <entry id>, a monitor's output on stdin: "GAME" for each EntriesChanged with the entry in `changed`,
# "LOCATIONS" for each LocationsChanged, and at each line "SEEN <games> <locations>" so far.
drive_signals_of='
import json, sys
games = places = 0
for line in sys.stdin:
    try:
        m = json.loads(line)
    except ValueError:
        continue
    data = m.get("payload", {}).get("data", [])
    if m.get("member") == "LocationsChanged":
        places += 1
    elif m.get("member") == "EntriesChanged" and len(data) == 4 and sys.argv[1] in data[2]:
        games += 1
    print("SEEN %d %d" % (games, places))
'
# drive_is_there <when>: the location and its game, with its drive in.
drive_is_there() {
    local held
    wait_for "$roms_wait" drive_game_said true
    if drive_game_is true; then pass "$1, the game is available"; else bad "$1, the game is not available: '$(drive_game)'"; return 1; fi
    expect "$1, its location is present, not read-only, with free bytes and its size" "$(drive_location)" '^present=True read_only=False entries=1 free=yes size=yes$'
    out="$(probe gd-open "$dr_one" nobody)"
    expect "$1, OpenEntry answers the game's fd" "$out" '^OPEN status=ok members=1 fds=1'
    expect "$1, that fd does not reopen for writing as nobody" "$out" '^REOPEN drive.nes as nobody O_RDWR: EACCES'
    held="$(find "$proc/$(main_pid)/fd" -lname "$ram_mp*" 2>/dev/null)"
    if [ -z "$held" ]; then pass "$1, the service holds nothing open on the drive"; else bad "$1, the service holds $(echo "$held" | wc -l) files open on the drive"; fi
}
# drive_is_away <when>: they stay listed, and nothing opens or deletes the game.
drive_is_away() {
    wait_for "$roms_wait" drive_game_said false
    if drive_game_is false; then pass "$1, the game is listed, not available"; else bad "$1, the game is '$(drive_game)', want it not available"; fi
    expect "$1, its location is listed, not present, with its size" "$(drive_location)" '^present=False read_only=False entries=1 free=no size=yes$'
    expect "$1, OpenEntry is unavailable" "$(probe gd-open "$dr_one")" '^OPEN status=unavailable members=0 fds=0'
    expect "$1, Delete is unavailable" "$(shell_call Delete as 1 "$dr_one")" '^sas "unavailable" 0$'
}
# drive_started: an exFAT volume with the game $dr_one is a location of the service, which was started with it in; else false,
# and nothing of it is left.
drive_started() {
    put_helpers || { bad "cannot copy the probe to $helpers"; return 1; }
    ram_ready exfat || return
    drive_home || { ram_unplug; return 1; }
    backup_index
    { write_index "$ram_mp/RuyaOS/ROMs" "$dr_one:drive.nes" && drive_index && chown "$gd_user:$gd_user" "$index" && chmod 0600 "$index" && restart_unit; } \
        || { bad "$unit did not answer after the restart with a location in its index"; unplant; return 1; }
    drive_is_there "at the service's start" || { unplant; return 1; }
}
check_drive_attach() {
    local signals="$work/drive-signals" mon out
    echo "--- drive-attach: a location on a drive (ADR-048 A42, RUY-2234)"
    drive_started || return
    busctl --system monitor --json=short --match "type='signal',sender='$dest',path='$opath',member='EntriesChanged'" \
        --match "type='signal',sender='$dest',path='$opath',member='LocationsChanged'" > "$signals" 2>&1 &
    mon=$!
    sleep "$mon_pause"
    if ram_save && ram_unplug; then
        drive_is_away "unplugged"
        if ram_ready exfat; then
            # Nothing says that a volume was looked at and is no location: the pause is what an attach would have needed.
            if drive_home; then sleep "$mon_pause"; drive_is_away "with a volume formatted again"; fi
            ram_unplug
        fi
        if ram_ready saved; then drive_is_there "plugged in again"; ram_unplug; fi
    else bad "the volume was not kept, or stays"; fi
    # It went, came and went.
    wait_for "$roms_wait" signals_have "$signals" "$drive_signals_of" "SEEN 3 3" "$dr_one"
    kill "$mon" 2>/dev/null; wait "$mon" 2>/dev/null
    out="$(bus_json "$drive_signals_of" "$dr_one" < "$signals" | tail -1)"
    if [ "$out" = "SEEN 3 3" ]; then pass "EntriesChanged named the game and LocationsChanged came each time the drive went or came"
    else bad "the drive went, came and went: EntriesChanged with the game and LocationsChanged were '${out:-SEEN nothing}', want SEEN 3 3"; fi
    rm -f "$signals"
    unplant
}

# drive-location (RUY-2235, ADR-048 A42.1). The location of the volume in hand is $dr_place.
# $drive_state_of <volume id>, LocationDrives' JSON on stdin: "<state> <location, or ->".
drive_state_of='
import json, sys
try:
    drives = json.load(sys.stdin)["data"][1]
except (ValueError, KeyError, IndexError):
    sys.exit(0)
for d in drives:
    get = lambda k: d.get(k, {}).get("data")
    if get("volume") == sys.argv[1]:
        print(get("state"), get("location") or "-")
'
drive_state() { busctl --system --json=short call "$dest" "$opath" "$dest" LocationDrives 2>/dev/null | bus_json "$drive_state_of" "$ram_vid"; }
drive_location_present() { drive_location | grep -q "^present=$1 "; }
drive_marker() { cat "$ram_mp/RuyaOS/ROMs/ruyaos-location.json" 2>&1 | tr -d '\r'; }
# drive_files: what is on the drive outside the console's folder, names and bytes.
drive_files() { (cd "$ram_mp" && { find . -path ./RuyaOS/ROMs -prune -o -print; find . -path ./RuyaOS/ROMs -prune -o -type f -exec sha1sum {} +; } | sort); }
# drive_taken <volume id>: AddLocation's answer ($dr_said) is another than not-found, which it says, changing nothing, until
# ruya-gamedata itself has seen the volume. Nothing else says that it has: LocationDrives asks Devices1.
drive_taken() {
    dr_said="$(shell_call AddLocation 'ssa{sv}' "$1" check 0)"
    case "$dr_said" in *'"not-found"'*) return 1 ;; esac
}
# drive_added <when> [plugged]: AddLocation of the volume answers $dr_place (the first time: a new id, which it is from then
# on), and everything says so. Asked again while it says not-found only when the drive was just plugged in.
drive_added() {
    local out id dr_said="" since=$SECONDS
    if [ "${2:-}" = plugged ]; then
        wait_for "$roms_wait" drive_taken "$ram_vid"
        echo "info: $1, ruya-gamedata knew the drive after $((SECONDS - since)) s"
    else
        drive_taken "$ram_vid"
    fi
    out="$dr_said"
    id="$(echo "$out" | sed -n 's/^sss "ok" "\([0-9a-f]\{32\}\)" ""$/\1/p')"
    if [ -n "$id" ] && [ "$id" = "${dr_place:-$id}" ]; then pass "$1, AddLocation answers ok and ${dr_place:+the same }location $id"
    else bad "$1, AddLocation answers '$out', want ok and ${dr_place:-a new id}"; return 1; fi
    dr_place="${dr_place:-$id}"
    drive_is_added "$1"
}
# drive_is_added <when>: the location is listed with its drive in; drive_kept <when>: its marker and the player's files.
drive_is_added() {
    expect "$1, the location is present, not read-only, with free bytes and its size" "$(drive_location)" '^present=True read_only=False entries=0 free=yes size=yes$'
    expect "$1, LocationDrives says added" "$(drive_state)" "^added $dr_place\$"
    drive_kept "$1"
}
drive_kept() {
    expect "$1, the marker on the drive has its id" "$(drive_marker)" "\"id\": ?\"$dr_place\""
    if [ "$(drive_files)" = "$dl_files" ]; then pass "$1, the player's files on the drive are the same"
    else bad "$1, the player's files changed: $(diff <(echo "$dl_files") <(drive_files) | tr '\n' ' ')"; fi
}
# drive_forgotten <when>: RemoveLocation answers ok and the location is listed no more.
drive_forgotten() {
    expect "$1, RemoveLocation answers ok" "$(shell_call RemoveLocation 'sa{sv}' "$dr_place" 0)" '^s "ok"$'
    if [ -z "$(drive_location)" ]; then pass "$1, the location is gone from the list"; else bad "$1, the location is still listed: '$(drive_location)'"; fi
}
# drive_out_and_in <when it is out> [<command>...]: the drive goes, the command runs without it, and it comes back.
drive_out_and_in() {
    { ram_save && ram_unplug; } || { bad "the volume was not kept, or stays"; return 1; }
    "${@:2}" "$1"
    ram_ready saved
}
drive_is_out() {
    wait_for "$roms_wait" drive_location_present False
    expect "$1, the location is listed, not present, with its size" "$(drive_location)" '^present=False read_only=False entries=0 free=no size=yes$'
}
drive_is_out_forgotten() { drive_is_out "$1" && drive_forgotten "$1"; }
# drive_players <the volume's name>: files of the player's own on it, in the console's folder too.
drive_players() {
    as ruya-shell sh -c 'umask 022; mkdir -p "$1/Photos" "$1/RuyaOS" && printf ruya-check-photo > "$1/Photos/one.jpg" && printf ruya-check-notes > "$1/RuyaOS/notes.txt"' sh "$ram_mp" \
        || { bad "ruya-shell cannot write to the $1 volume"; return 1; }
}
# location_steps <the volume's name>: from never added to forgotten twice; false at the first step the rest cannot do without.
location_steps() {
    local dr_place="" dl_files
    drive_players "$1" || return 1
    dl_files="$(drive_files)"
    expect "the $1 volume was never added: LocationDrives says free" "$(drive_state)" '^free -$'
    drive_added "$1, added" plugged || return 1
    drive_added "$1, added again" || return 1
    drive_out_and_in "$1, unplugged" drive_is_out || return 1
    wait_for "$roms_wait" drive_location_present True
    drive_is_added "$1, plugged in again"
    drive_added "$1, plugged in and added again" || return 1
    drive_out_and_in "$1, removed while unplugged" drive_is_out_forgotten || return 1
    expect "$1, back after it was removed, LocationDrives says free" "$(drive_state)" '^free -$'
    drive_added "$1, added after it was removed" plugged || return 1
    drive_forgotten "$1, removed while plugged in"
    expect "$1, removed while plugged in, LocationDrives says free" "$(drive_state)" '^free -$'
    drive_kept "$1, removed while plugged in"
}
check_drive_location() {
    local kind
    echo "--- drive-location: a location is added on a drive and removed (ADR-048 A42.1, RUY-2235)"
    backup_index
    # Nothing is planted: the service goes on with its own index.
    restart_unit || { bad "$unit did not answer after the restart"; unplant; return; }
    for kind in exfat vfat clean; do
        ram_ready "$kind" || continue
        location_steps "$(ram_name "$kind")"
        ram_unplug
    done
    unplant
}

# drive-change (RUY-2236, ADR-048 A42). $dr_one is deleted, $dr_two filed under $dr_new; $dr_other is a set nobody names.
dr_new=snes
# change_home: a player's files, and the console's folder with its marker, the two games and the set nobody names.
change_home() {
    drive_home || return 1
    as ruya-shell sh -c 'umask 022; mkdir -p "$1/Photos" "$2/$3" "$2/$4" && printf ruya-check-photo > "$1/Photos/one.jpg" && printf ruya-check-two > "$2/$3/two.nes" && printf ruya-check-theirs > "$2/$4/theirs.nes"' \
        sh "$ram_mp" "$ram_mp/RuyaOS/ROMs" "$sys/$dr_two" "$sys/$dr_other" || { bad "ruya-shell cannot write to the volume at $ram_mp"; return 1; }
}
# change_files: every file of the drive but the two games', names and bytes.
change_files() { (cd "$ram_mp" && find . -type f ! -path "*$dr_one/*" ! -path "*$dr_two/*" -exec sha1sum {} + | sort); }
# change_folders <id> [<root>]: where the drive (or the collection there) has a folder of that id, its hidden name too.
change_folders() { (cd "${2:-$ram_mp/RuyaOS/ROMs}" && find . -name "*$1" | sort | paste -sd' '); }
# change_plan: how many sets pending.json names.
change_plan() { python3 -I -c 'import json, os, sys
print(len(json.load(open(sys.argv[1], encoding="utf-8"))["sets"]) if os.path.exists(sys.argv[1]) else 0)' "$state/pending.json" 2>&1 | tr -d '\r'; }
change_two() { call ManageList 'a{sv}uu' 1 ids as 1 "$dr_two" 0 1; }
change_two_there() { change_two | grep -q '^[^w].*"available" b true'; }
# change_settled: it is available and nothing is left to do (or the fake's "withheld: <the answer>", which ends the wait).
change_settled() { { change_two_there && [ "$(change_plan)" = 0 ]; } || change_two | grep -q '^withheld: '; }
# change_kept <when>: what no change may touch is the same, and no change is left to do.
change_kept() {
    if [ "$(change_files)" = "$dc_files" ]; then pass "$1, all other files on the drive are the same"
    else bad "$1, other files on the drive changed: $(diff <(echo "$dc_files") <(change_files) | tr '\n' ' ')"; fi
    expect "$1, the plan names no set" "$(change_plan)" '^0$'
}
# change_two_is <when>: the filed game is in its new system's folder alone, whole, and available.
change_two_is() {
    wait_for "$roms_wait" change_settled
    if change_two_there; then pass "$1, the filed game is available"; else bad "$1, the filed game is not available: '$(change_two)'"; fi
    expect "$1, its folder is $dr_new's alone" "$(change_folders "$dr_two")" "^\./$dr_new/$dr_two\$"
    expect "$1, its file is whole" "$(cat "$ram_mp/RuyaOS/ROMs/$dr_new/$dr_two/two.nes" 2>&1 | tr -d '\r')" '^ruya-check-two$'
}
# change_cut <when>: the drive is out, and a Delete of the filed game was cut short after its folder got its hidden name.
change_cut() {
    { systemctl stop "$unit" \
        && printf '{"version":1,"sets":[{"dir":"%s","id":"%s","location":"%s"}]}' "$dr_new" "$dr_two" "$dr_place" > "$state/pending.json" \
        && chown "$gd_user:$gd_user" "$state/pending.json" && chmod 0600 "$state/pending.json" && restart_unit; } \
        || { bad "$1, $unit did not answer after the restart with a plan"; return; }
    expect "$1, the service's start keeps the plan" "$(change_plan)" '^1$'
}
# change_steps <the volume's name>
change_steps() {
    local dc_files
    change_home || return
    dc_files="$(change_files)"
    { write_index "$ram_mp/RuyaOS/ROMs" "$dr_one:drive.nes" "$dr_two:two.nes" && drive_index && chown "$gd_user:$gd_user" "$index" && chmod 0600 "$index" && restart_unit; } \
        || { bad "$unit did not answer after the restart with a location in its index"; return; }
    wait_for "$roms_wait" change_settled
    expect "$1, SetSystem files a game under $dr_new" "$(shell_call SetSystem ass 1 "$dr_two" "$dr_new")" '^saa\{sv\} "ok" 0$'
    change_two_is "$1, filed"
    change_kept "$1, filed"
    expect "$1, Delete removes the other game" "$(shell_call Delete as 1 "$dr_one")" "^sas \"ok\" 1 \"$dr_one\"\$"
    expect "$1, deleted, no folder of it is left" "$(change_folders "$dr_one")" '^$'
    change_kept "$1, deleted"
    drive_out_and_in "$1, unplugged" true || return
    change_two_is "$1, plugged in again"
    expect "$1, plugged in again, the deleted game is not listed" "$(drive_game)" '^saa\{sv\} "ok" 0$'
    change_kept "$1, plugged in again"
    as ruya-shell mv "$ram_mp/RuyaOS/ROMs/$dr_new/$dr_two" "$ram_mp/RuyaOS/ROMs/$dr_new/.$dr_two" || { bad "$1, ruya-shell cannot hide the game's folder"; return; }
    drive_out_and_in "$1, a Delete cut short" change_cut || return
    change_two_is "$1, back after a Delete cut short"
    change_kept "$1, back after a Delete cut short"
}
check_drive_change() {
    local kind
    echo "--- drive-change: games on a drive are filed and deleted (ADR-048 A42, RUY-2236)"
    backup_index
    for kind in exfat vfat clean; do
        ram_ready "$kind" || continue
        change_steps "$(ram_name "$kind")"
        ram_unplug
    done
    unplant
}

# drive-move (RUY-2277, ADR-048 A42.8). $dr_one is one file of $mv_mib MiB, $dr_two a set of two files, $dr_other one of 4 GiB, all hole.
mv_mib="${ROMS_MOVE_MIB:-64}"
# ram_pull: the drive is pulled out: nothing is unmounted or flushed, and the module keeps what reached the disk. ram_back
# <kind>: it is plugged in again.
ram_slot_find() { ram_slot="$(lsblk -dnro HCTL "$(ram_disk)" 2>/dev/null | tr -d '\r ')"; [ -n "$ram_slot" ] && ram_out="$sys_dir/class/scsi_device/$ram_slot/device/delete"; }
ram_pull() { ram_slot_find && echo 1 > "$ram_out" && wait_for "$roms_wait" ram_unlisted; }
ram_back() { echo '- - -' > "$sys_dir/class/scsi_host/host${ram_slot%%:*}/scan" && ram_mounted "$1"; }
# ram_read_only <kind>: the drive is a read-only one; ram_writable <kind>: it is as it was. exFAT and FAT are remounted.
# ntfs-3g (fuseblk) refuses a remount ("No changes allowed in reconfigure"): an NTFS drive is unmounted and mounted again at
# the same place with ro, and to be writable it is plugged in anew, so that Devices1 mounts it with the options it had (those
# of ntfs-3g's owner and masks are in no mount table). The service is waited for both times: it must have seen the drive go
# before what it says of the read-only one means anything.
ram_read_only() {
    case "$1" in
    exfat|vfat) mount -i -o remount,ro "$ram_mp" ;;
    *)
        ram_unmounted || return 1
        wait_for "$roms_wait" drive_location_present False
        # udisks removes the folder of a mount it made once nothing is mounted there.
        mkdir -p "$ram_mp" && mount -t ntfs-3g -o ro,nosuid,nodev,noexec "$(ram_disk)" "$ram_mp" || return 1
        wait_for "$roms_wait" drive_location_present True ;;
    esac
}
ram_writable() {
    case "$1" in
    exfat|vfat) mount -i -o remount,rw "$ram_mp" ;;
    *)
        ram_unmounted || return 1
        rmdir "$ram_mp" 2>/dev/null
        ram_pull && ram_back "$1" ;;
    esac
}
# disk_read_kib: what was read from the disk itself since it was plugged in.
disk_read_kib() { awk '{ print int($3 / 2) }' "$sys_dir/block/$(basename "$(ram_disk)")/stat" 2>/dev/null; }
# $move_job_of <job>, ListJobs' JSON on stdin: "<kind> <state> <status> <reason> <phase> moved=.. bytes_moved=.. problems=.. location=.. added=.. from=.. <bytes_done>".
move_job_of='
import json, sys
try:
    jobs = json.load(sys.stdin)["data"][1]
except (ValueError, KeyError, IndexError):
    sys.exit(0)
for owner, rec in jobs:
    get = lambda k: rec.get(k, {}).get("data", "-")
    if get("id") == sys.argv[1]:
        print(get("kind"), get("state"), get("status") or "-", get("reason") or "-", get("phase"),
              *("%s=%s" % (k, get(k)) for k in ("moved", "bytes_moved", "problems", "location", "added")), "from=%s" % (get("from") or "none"), get("bytes_done"))
'
move_look() { mv_said="$(busctl --system --json=short call "$dest" "$opath" "$dest" ListJobs 2>/dev/null | bus_json "$move_job_of" "$mv_job")"; }
move_ended() { move_look; case "$mv_said" in *" finished "*) return 0 ;; esac; return 1; }
# move_begun <bytes>: the job has copied more than that (or it ended).
move_begun() { move_ended || [ "$(echo "${mv_said##* }" | tr -dc '0-9' | sed 's/^$/0/')" -gt "$1" ]; }
# move_start <when> <location> <id>...: the shell's Move of the games; its job in $mv_job.
move_start() {
    local out
    out="$(shell_call Move 'a{sv}ssa{sv}' 1 ids as "$(($# - 2))" "${@:3}" "$2" check 0)"
    mv_job="$(echo "$out" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    [ -n "$mv_job" ] || { bad "$1, Move answers '$out', want ok and a job"; return 1; }
}
# move_whole <when> <location> <moved> <id>...: such a move, between the console and the drive, ends ok with so many games moved.
move_whole() {
    local from=internal
    [ "$2" != internal ] || from="$dr_place"
    move_start "$1" "$2" "${@:4}" || return 1
    wait_for "$imp_wait" move_ended
    expect "$1, the job ends ok" "$mv_said" "^rom-move finished ok - copy moved=$3 bytes_moved=[0-9]+ problems=0 location=$2 added=0 from=$from "
}
# move_running <when> <location> <bytes> [<id>...]: the big game's move (or those games') from or to the slowed drive, more
# than so many bytes in.
move_running() {
    local -a ids=("${@:4}")
    [ "${#ids[@]}" != 0 ] || ids=("$dr_one")
    wait_for "$roms_wait" slow_disk || { bad "$1, the drive is not slowed"; return 1; }
    echo 3 > "$drop_caches"
    move_start "$1" "$2" "${ids[@]}" || return 1
    wait_for "$imp_wait" move_begun "$3"
    case "$mv_said" in "rom-move running "*) pass "$1, the game is being copied (${mv_said##* } bytes)" ;; *) bad "$1, the job is '$mv_said', want it running: nothing is cut short"; return 1 ;; esac
}
fast_disk() { { echo 0 > "$scsi_debug_dir/ndelay"; } 2>/dev/null; }
move_root() { if [ "$1" = internal ]; then echo "$coll"; else echo "$ram_mp/RuyaOS/ROMs"; fi; }
move_sums() { (cd "$1/$sys/$2" 2>/dev/null && sha1sum -- * | sort -k2); }
# move_places <id>: the location of each index entry of that id.
move_places() {
    python3 -I -c 'import json, sys
print(*(e.get("location") or "internal" for e in json.load(open(sys.argv[1], encoding="utf-8"))["entries"] if e["id"] == sys.argv[2]))' "$index" "$1" 2>&1 | tr -d '\r'
}
move_shown() { call ManageList 'a{sv}uu' 1 ids as 1 "$1" 0 1; }
move_settled() { local out; out="$(move_shown "$1")"; { echo "$out" | grep -q '^[^w].*"available" b true' && [ "$(change_plan)" = 0 ]; } || echo "$out" | grep -q '^withheld: '; }
# move_one <when> <location> <id>...: of each game there is one complete copy, there, listed, and it opens.
move_one() {
    local id other want files
    other=internal; [ "$2" != internal ] || other="$dr_place"
    for id in "${@:3}"; do
        want="$mv_one"; files=1
        [ "$id" != "$dr_two" ] || { want="$mv_two"; files=2; }
        wait_for "$roms_wait" move_settled "$id"
        expect "$1, the index has ${id: -2} once, at its place" "$(move_places "$id")" "^$2\$"
        if [ "$(move_sums "$(move_root "$2")" "$id")" = "$want" ]; then pass "$1, the listed copy of ${id: -2} is whole"; else bad "$1, the listed copy of ${id: -2} is not what it was"; fi
        expect "$1, that is its only folder there" "$(change_folders "$id" "$(move_root "$2")")" "^\./$sys/$id\$"
        expect "$1, nothing of ${id: -2} is left at the other place" "$(change_folders "$id" "$(move_root "$other")")" '^$'
        expect "$1, ${id: -2} opens" "$(probe gd-open "$id")" "^OPEN status=ok members=$files fds=$files"
    done
    expect "$1, the plan names no set" "$(change_plan)" '^0$'
    drive_kept "$1"
}
# move_pulled_when_listed <id> <location>: the drive is pulled out in the moment the index names the game there.
move_pulled_when_listed() {
    ram_slot_find || return 1
    python3 -I - "$index" "$1" "$2" "$ram_out" <<'PY' && wait_for "$roms_wait" ram_unlisted
import json, sys, time
path, game, place, out = sys.argv[1:]
end = time.monotonic() + 60
while time.monotonic() < end:
    try:
        entries = json.load(open(path, encoding="utf-8"))["entries"]
    except (OSError, ValueError):
        entries = []
    if any(e["id"] == game and (e.get("location") or "internal") == place for e in entries):
        open(out, "w").write("1")
        sys.exit(0)
    time.sleep(0.002)
sys.exit("the index never named %s" % place)
PY
}
# move_cut <when> <from> <to> <bytes>: the drive is pulled out while the big game is copied, more than so many bytes in.
move_cut() {
    move_running "$1" "$3" "$4" || { fast_disk; return 1; }
    ram_pull || { bad "$1, the drive is still listed"; return 1; }
    move_after_pull "$1" "$2"
}
# move_after_pull <when> <from>: the drive went during the big game's move: it is where it was.
move_after_pull() {
    wait_for "$roms_wait" ram_unlisted
    wait_for "$imp_wait" move_ended
    expect "$1, the job ends and nothing moved" "$mv_said" '^rom-move finished (failed [a-z-]+|ok -) copy moved=0 bytes_moved=0 '
    wait_for "$roms_wait" fast_disk
    ram_back "$mv_kind" || return 1
    move_one "$1" "$2" "$dr_one"
}
# move_reread_cut <when> <from> <to>: the drive is pulled out while the copy on it is read back, at the third read of it: the
# read waits until the drive is gone. No clock could hit that on NTFS, where ntfs-3g reads the copy from memory (RUY-2307).
move_reread_cut() {
    local said="$work/pull-said" puller
    ram_slot_find || { bad "$1, the drive's slot is not known"; return 1; }
    probe pull-at-read "$ram_mp" "/.$dr_one/" 3 "$ram_out" > "$said" &
    puller=$!
    wait_for "$roms_wait" grep -q '^PULL ' "$said"
    grep -q '^PULL ready$' "$said" && move_start "$1" "$3" "$dr_one" || { bad "$1, nothing is cut short: $(cat "$said")"; kill "$puller" 2>/dev/null; return 1; }
    wait "$puller"
    expect "$1, that is when the drive went" "$(tail -n 1 "$said")" '^PULL done at read 3, gone$'
    grep -q '^PULL done ' "$said" || return 1
    rm -f "$said"
    move_after_pull "$1" "$2"
}
# move_killed <when> <from> <to>: the service is killed meanwhile.
move_killed() {
    move_running "$1" "$3" 0 || { fast_disk; return 1; }
    systemctl kill -s KILL "$unit"
    wait_for "$roms_wait" fast_disk
    restart_unit || { bad "$1, $unit did not answer after the restart"; return 1; }
    move_look
    expect "$1, the job is known as interrupted, and where it came from" "$mv_said" '^rom-move finished failed interrupted copy moved=0 bytes_moved=0 .* from=(internal|[0-9a-f]{32}) '
    move_one "$1" "$2" "$dr_one"
}
# move_listed_cut <when> <from> <to>: the drive is pulled out right after the index write that moves the set.
move_listed_cut() {
    move_start "$1" "$3" "$dr_two" && move_pulled_when_listed "$dr_two" "$3" || { bad "$1, the drive was not pulled out"; return 1; }
    wait_for "$imp_wait" move_ended
    echo "info: $1, the job: $mv_said"
    ram_back "$mv_kind" || return 1
    move_one "$1" "$3" "$dr_two"
}
# move_refused <when> <status> <id>...: the Move to the drive is refused with that status and makes no job.
move_refused() { expect "$1, the move is refused with $2" "$(shell_call Move 'a{sv}ssa{sv}' 1 ids as "$(($# - 2))" "${@:3}" "$dr_place" check 0)" "^ss \"$2\" \"\"\$"; }
# move_rules <name>: RUY-2307, all of the games or none: both are in the console, one of them is open, then the drive is too full.
move_rules() {
    local when="$1, one game is open" free fill="$ram_mp/ruya-check-full"
    expect "$when, OpenEntry answers ok" "$(call OpenEntry ss "$dr_two" ruya-check)" '^sa\(sh\) "ok" 2 '
    move_refused "$when" in-use "$dr_one" "$dr_two"
    expect "$when, SetHeld closes it" "$(call SetHeld sas ruya-check 0)" '^s "ok"$'
    when="$1, the drive is nearly full"
    free="$(df -B1 --output=avail "$ram_mp" | tail -1 | tr -dc '0-9')"
    # Room for the set of two files, and for half of the big game.
    head -c "$((free - big / 2))" /dev/zero > "$fill" || { bad "$when, it cannot be filled"; rm -f "$fill"; return 1; }
    expect "$when, CountMove needs more than the files have" "$(shell_call CountMove 'a{sv}s' 1 ids as 1 "$dr_one" "$dr_place" | awk '{ print $2, $3, ($4 == '"$big"'), ($5 > $4) }')" '^"ok" 1 1 1$'
    move_refused "$when" no-space "$dr_one" "$dr_two"
    rm -f "$fill"
    move_one "$when" internal "$dr_one" "$dr_two"
}
# many_plant: the small games on the drive, one file each that says which it is.
many_plant() {
    as ruya-shell sh -c 'umask 022; for n in $(seq 0 "$(($3 - 1))"); do d="$1/$2$(printf %024x "$n")"; { mkdir -p "$d" && printf "ruya-check-many-%s" "$n" > "$d/many.nes"; } || exit 1; done' \
        sh "$ram_mp/RuyaOS/ROMs/$sys" "$many_ids" "$many_n" || { bad "ruya-shell cannot write the small games to $ram_mp"; return 1; }
}
# many_are <when>: each of them is in the index once, whole at that place, and nowhere else.
many_are() {
    expect "$1, each small game is listed once, whole, and nowhere else" "$(python3 -I - "$index" "$many_ids" "$sys" "$coll" "$ram_mp/RuyaOS/ROMs" 2>&1 <<'PY' | tr -d '\r'
import json, os, sys
path, ids, system, inside, drive = sys.argv[1:]
there = {(root, n.lstrip(".")): n for root in (inside, drive) if os.path.isdir(os.path.join(root, system))
         for n in os.listdir(os.path.join(root, system)) if n.lstrip(".").startswith(ids)}
listed = [(drive if e.get("location") else inside, e["id"]) for e in json.load(open(path, encoding="utf-8"))["entries"] if e["id"].startswith(ids)]
def is_whole(root, one):
    try:
        with open(os.path.join(root, system, one, "many.nes"), encoding="utf-8") as f:
            return f.read() == "ruya-check-many-%d" % int(one[len(ids):], 16)
    except (OSError, ValueError):
        return False
print("listed=%d games=%d whole=%d elsewhere=%d" % (len(listed), len({one for _, one in listed}), sum(is_whole(*at) for at in listed), len(set(there) - set(listed))))
PY
)" "^listed=$many_n games=$many_n whole=$many_n elsewhere=0\$"
}
# lost_said <when> <since>: how the service saw that the drive was gone: its mount no longer opened, or its device was silent.
lost_said() { echo "info: $1, $unit says: $(journalctl -u "$unit" --since "$2" -o cat --no-pager 2>&1 | tr -d '\r' | grep -a ' is lost: ' | sort | uniq -c | paste -sd';')"; }
# move_many <the volume's name>: the drive is pulled out while many small games are copied from it: none of them is to blame.
move_many() {
    local when="$1, many small games" said since n
    local -a ids=()
    for ((n = 0; n < many_n; n++)); do ids+=("$many_ids$(printf %024x "$n")"); done
    many_plant || return 1
    drive_forgotten "$when"
    check_start "$when, added" || return 1
    wait_for "$imp_wait" move_ended
    many_are "$when, added"
    since="$(now)"
    move_running "$when, pulled out" internal 0 "${ids[@]}" || { fast_disk; return 1; }
    ram_pull || { bad "$when, pulled out, the drive is still listed"; return 1; }
    wait_for "$imp_wait" move_ended
    lost_said "$when, pulled out" "$since"
    expect "$when, pulled out, the job says so" "$mv_said" '^rom-move finished failed drive-gone copy '
    said="$(job_problems "$mv_job")"
    if [[ "$said" == "STATE ok "* ]] && ! echo "$said" | grep '^PROBLEM ' | grep -qv '|drive-gone$'; then pass "$when, pulled out, no game is blamed"
    else bad "$when, pulled out, a game is blamed: '$(echo "$said" | tr '\n' ' ')'"; fi
    wait_for "$roms_wait" fast_disk
    ram_back "$mv_kind" || return 1
    wait_for "$roms_wait" move_settled "$dr_two"
    many_are "$when, plugged in again"
    drive_kept "$when, plugged in again"
}
# move_measures <name>: whether the fsync of a folder is enough for a rename in it to outlast a pull, beside a rename with none
# (when that one lasts too, this drive shows nothing). It is printed, not judged: the service flushes the file system too.
move_measures() {
    local how
    for how in fsync nothing; do
        ram_slot_find || return 1
        python3 -I - "$ram_mp" "$how" "$ram_out" <<'PY' || { bad "$1, the rename was not measured"; return 1; }
import os, sys
root, how, out = sys.argv[1:]
new = os.path.join(root, "ruya-check-new-" + how)
with open(new + ".old", "w") as f:
    f.write("ruya-check")
    f.flush()
    os.fsync(f.fileno())
if hasattr(os, "sync"):
    os.sync()
os.rename(new + ".old", new)
if how == "fsync":
    d = os.open(root, os.O_RDONLY)
    os.fsync(d)
    os.close(d)
open(out, "w").write("1")
PY
        wait_for "$roms_wait" ram_unlisted && ram_back "$mv_kind" || return 1
        echo "measured: $1, a rename, then $how of its folder, then the drive pulled out: it has $(cd "$ram_mp" && ls -d "ruya-check-new-$how"* 2>/dev/null | paste -sd' ' | sed 's/^$/neither name/')"
        rm -f "$ram_mp/ruya-check-new-$how"*
    done
}
# move_plant: the three games in the console's collection, and the location in the index.
# move_plant: a big game, a set of two files as an import knows one (its real helper reads it in drive-check), one of 4 GiB.
move_plant() {
    local id
    for id in "$dr_one" "$dr_two" "$dr_other"; do entry "$coll" "$id"; done
    head -c "$((mv_mib * 1048576))" /dev/urandom > "$coll/$sys/$dr_one/drive.nes" && chown "$gd_user:$gd_user" "$coll/$sys/$dr_one/drive.nes" \
        && file "$coll" "$dr_two" disc.cue && file "$coll" "$dr_two" track.bin && file "$coll" "$dr_other" large.nes \
        && printf 'FILE "track.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' > "$coll/$sys/$dr_two/disc.cue" \
        && head -c 2352 /dev/urandom > "$coll/$sys/$dr_two/track.bin" \
        && write_index "$coll" "$dr_one:drive.nes" "$dr_two:disc.cue,track.bin" "$dr_other:large.nes" && drive_index internal \
        && truncate -s 4G "$coll/$sys/$dr_other/large.nes" \
        && python3 -I - "$index" "$dr_other" <<'PY' && chown "$gd_user:$gd_user" "$index" && chmod 0600 "$index" && restart_unit
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
for e in doc["entries"]:
    if e["id"] == sys.argv[2]:
        e["members"][0]["size"] = 1 << 32
json.dump(doc, open(sys.argv[1], "w", encoding="utf-8"))
PY
}
# move_steps <the volume's name>: both games to the drive and back, then every way a move is cut short.
move_steps() {
    local dl_files mv_job="" mv_said="" mv_one mv_two before read code big=$((mv_mib * 1048576))
    drive_players "$1" && drive_marked || return
    dl_files="$(drive_files)"
    move_plant || { bad "$unit did not answer after the restart with three games and a location in its index"; return; }
    mv_one="$(move_sums "$coll" "$dr_one")"; mv_two="$(move_sums "$coll" "$dr_two")"
    wait_for "$roms_wait" drive_location_present True

    before="$(disk_read_kib)"
    move_whole "$1, to the drive" "$dr_place" 2 "$dr_one" "$dr_two" || return
    read=$(($(disk_read_kib) - ${before:-0}))
    # The copy is read back once. Judged on the kernel's own file systems; ntfs-3g has a cache below the one the service empties.
    echo "measured: $1, the move read $read KiB from the drive itself; the big game has $((mv_mib * 1024)) KiB"
    case "$mv_kind" in exfat|vfat)
        if [ "$read" -ge $((mv_mib * 1024 * 9 / 10)) ]; then pass "$1, the copy was read back from the drive itself"; else bad "$1, the copy was read back from the cache, not from the drive"; fi ;;
    esac
    move_one "$1, to the drive" "$dr_place" "$dr_one" "$dr_two"
    expect "$1, on the drive already: nothing to move" "$(shell_call Move 'a{sv}ssa{sv}' 1 ids as 1 "$dr_two" "$dr_place" check 0)" '^ss "ok" ""$'

    move_cut "$1, pulled out while it is copied from the drive" "$dr_place" internal 0 || return
    move_killed "$1, killed while it is copied from the drive" "$dr_place" internal || return
    move_listed_cut "$1, pulled out when the console's copy is listed" "$dr_place" internal || return
    move_whole "$1, back to the console" internal 1 "$dr_one" || return
    move_one "$1, back to the console" internal "$dr_one" "$dr_two"
    move_rules "$1" || return

    move_running "$1, cancelled" "$dr_place" 0 || { fast_disk; return; }
    expect "$1, CancelJob answers ok" "$(shell_call CancelJob ssb "$mv_job" check true)" '^s "ok"$'
    wait_for "$imp_wait" move_ended
    expect "$1, cancelled, the job says so" "$mv_said" '^rom-move finished cancelled - copy moved=0 bytes_moved=0 '
    wait_for "$roms_wait" fast_disk
    move_one "$1, cancelled" internal "$dr_one"

    move_cut "$1, pulled out while it is copied to the drive" internal "$dr_place" 0 || return
    move_reread_cut "$1, pulled out while the copy is read back" internal "$dr_place" || return
    move_killed "$1, killed while it is copied to the drive" internal "$dr_place" || return
    move_listed_cut "$1, pulled out when the drive's copy is listed" internal "$dr_place" || return

    # FAT cannot have it, so it needs no room and the job names it; on the others it has none.
    if [ "$mv_kind" = vfat ]; then
        move_start "$1, a file of 4 GiB" "$dr_place" "$dr_other" || return
        wait_for "$imp_wait" move_ended
        expect "$1, a file of 4 GiB stays and is a problem" "$mv_said" '^rom-move finished ok - copy moved=0 bytes_moved=0 problems=1 '
        expect "$1, its reason is too-big" "$(job_problems "$mv_job")" '\|too-big$'
    else move_refused "$1, a file of 4 GiB" no-space "$dr_other"; fi
    expect "$1, nothing of it was copied" "$(change_folders "$dr_other")" '^$'
    expect "$1, it is where it was" "$(move_places "$dr_other")" '^internal$'

    if ram_read_only "$mv_kind"; then
        # Told in the answer when the service has looked at the drive since, else by the job.
        code="$(shell_call Move 'a{sv}ssa{sv}' 1 ids as 1 "$dr_one" "$dr_place" check 0)"
        mv_job="$(echo "$code" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
        [ -z "$mv_job" ] || { wait_for "$imp_wait" move_ended; code="$mv_said"; }
        expect "$1, read-only, the move is refused" "$code" '^(ss "read-only" ""$|rom-move finished failed drive-read-only copy moved=0 bytes_moved=0 )'
    else bad "$1, the drive cannot be made read-only"; fi
    ram_writable "$mv_kind" || { bad "$1, the drive stays read-only"; return; }
    move_one "$1, read-only" internal "$dr_one"
    move_many "$1" || return
    case "$mv_kind" in exfat|vfat) ;; *) move_measures "$1" ;; esac
}
# on_move_drives <steps> <kind>...: the steps on each such volume, which has room for the games.
on_move_drives() {
    # The console keeps a reserve free (ruya_ids::ROM_RESERVE_BYTES, 2 GiB); 128 MiB for the copy's folder and the index.
    local free need=$((2048 + 2 * mv_mib + 128))
    put_helpers || { bad "cannot copy the probe to $helpers"; return; }
    free="$(df -BM --output=avail "$coll" | tail -1 | tr -dc '0-9')"
    if [ "$free" -lt "$need" ]; then bad "$free MiB free for the collection, $need MiB needed"; return; fi
    backup_index
    for mv_kind in "${@:2}"; do
        ram_ready "$mv_kind" $((2 * mv_mib + 32)) || continue
        "$1" "$(ram_name "$mv_kind")"
        wait_for "$roms_wait" fast_disk
        ram_unplug
    done
    unplant
}
check_drive_move() {
    echo "--- drive-move: games move between the console and a drive (ADR-048 A42.8, RUY-2277)"
    on_move_drives move_steps exfat vfat clean
}

# drive-eject (RUY-2297, 02 1.12), with drive-move's games and helpers.
eject_answer() { as ruya-shell busctl --system call org.ruyaos.Devices1 /org/ruyaos/Devices1 org.ruyaos.Devices1.Storage Eject s "$ram_vid" 2>&1 | tr -d '\r'; }
ram_is_mounted() { [ "$(ram_volume | cut -d' ' -f2)" = True ]; }
ram_not_mounted() { ! ram_is_mounted; }
# eject_busy <when>: Eject answers busy and the volume stays.
eject_busy() {
    expect "$1, Eject is busy" "$(eject_answer)" '^s "busy"$'
    if ram_is_mounted; then pass "$1, the volume stays mounted"; else bad "$1, the volume is '$(ram_volume)', want it mounted"; return 1; fi
}
eject_steps() {
    local dl_files mv_job="" mv_said="" mv_one mv_two held out
    drive_players "$1" && drive_marked || return
    dl_files="$(drive_files)"
    move_plant || { bad "$unit did not answer after the restart with three games and a location in its index"; return; }
    mv_one="$(move_sums "$coll" "$dr_one")"; mv_two="$(move_sums "$coll" "$dr_two")"
    wait_for "$roms_wait" drive_location_present True
    move_whole "$1, a game for the drive" "$dr_place" 1 "$dr_two" || return
    move_one "$1, a game for the drive" "$dr_place" "$dr_two"

    exec {held}< "$ram_mp/RuyaOS/ROMs/$sys/$dr_two/track.bin" || { bad "$1, the game's file does not open"; return; }
    eject_busy "$1, a file of a game is open"
    out=$?
    exec {held}<&-
    [ "$out" = 0 ] || return

    move_running "$1, a move to the drive" "$dr_place" 0 || { fast_disk; return; }
    eject_busy "$1, a move to the drive" || { fast_disk; return; }
    move_look
    expect "$1, a move to the drive, it runs on" "$mv_said" '^rom-move running '
    expect "$1, a move to the drive, CancelJob answers ok" "$(shell_call CancelJob ssb "$mv_job" check true)" '^s "ok"$'
    wait_for "$imp_wait" move_ended
    expect "$1, a move to the drive, it ends cancelled" "$mv_said" '^rom-move finished cancelled - copy moved=0 bytes_moved=0 '
    wait_for "$roms_wait" fast_disk
    out="$(eject_answer)"
    echo "info: $1, after the move Eject answers $out"
    # Only an Eject that began unmounts the volume: a refused one is not waited for.
    case "$out" in
        's "ok"'|'s "failed"') pass "$1, after the move Eject is busy no more"; wait_for "$roms_wait" ram_not_mounted ;;
        *) bad "$1, after the move Eject answers '$out'" ;;
    esac
    if ram_is_mounted; then bad "$1, after the move the volume is still mounted"; else pass "$1, after the move the volume is not mounted"; fi
    expect "$1, after the move, the big game's place" "$(move_places "$dr_one")" '^internal$'
    if [ "$(move_sums "$coll" "$dr_one")" = "$mv_one" ]; then pass "$1, after the move the big game is whole in the console"; else bad "$1, after the move the big game is not what it was"; fi
}
check_drive_eject() {
    echo "--- drive-eject: a drive with games is ejected (02 1.12, RUY-2297)"
    on_move_drives eject_steps exfat
}

# drive-check (RUY-2289, ADR-048 A42.11), with drive-move's games and helpers.
# check_tree: every file and folder of the drive, names and bytes.
check_tree() { (cd "$ram_mp" && { find . -print; find . -type f -exec sha1sum {} +; } | sort); }
# check_beside: what is on the drive beside the two games: a set with the id of a game of the console, a cut change, a folder of
# no system, an empty one in a set's place and, where the file system has links, one in a set's place.
check_beside() {
    as ruya-shell sh -c 'umask 022; mkdir -p "$1/$2" "$1/$3" "$1/$4" "$1/Photos" && printf ruya-check-theirs > "$1/$2/theirs.nes" && printf ruya-check-cut > "$1/$3/cut.nes" && printf ruya-check-photo > "$1/Photos/two.jpg"' \
        sh "$ram_mp/RuyaOS/ROMs" "$sys/$dr_other" "$sys/.$ck_cut" "$sys/$ck_empty" || return 1
    case "$mv_kind" in exfat|vfat) ;; *) as ruya-shell ln -s "$dr_one" "$ram_mp/RuyaOS/ROMs/$sys/$ck_link" ;; esac
}
# check_start <when> [plugged]: AddLocation answers the location it was, and the job of its check in $mv_job.
check_start() {
    local dr_said=""
    if [ "${2:-}" = plugged ]; then wait_for "$roms_wait" drive_taken "$ram_vid"; else drive_taken "$ram_vid"; fi
    mv_job="$(echo "$dr_said" | sed -n "s/^sss \"ok\" \"$dr_place\" \"\(job-[0-9]*\)\"\$/\1/p")"
    if [ -n "$mv_job" ]; then pass "$1, AddLocation answers the same location and a job"
    else bad "$1, AddLocation answers '$dr_said', want ok, $dr_place and a job"; return 1; fi
}
# check_same <when>: nothing on the drive changed.
check_same() {
    if [ "$(check_tree)" = "$ck_tree" ]; then pass "$1, every file and folder of the drive is the same"
    else bad "$1, the drive changed: $(diff <(echo "$ck_tree") <(check_tree) | head -5 | tr '\n' ' ')"; fi
}
# check_whole <when> <added> [plugged]: such a check ends ok with so many games added, and both are there.
check_whole() {
    check_start "$1" "${3:-}" || return 1
    wait_for "$imp_wait" move_ended
    expect "$1, the job ends ok" "$mv_said" "^rom-check finished ok - scan moved=0 bytes_moved=0 problems=$ck_problems location=$dr_place added=$2 from=none "
    move_one "$1" "$dr_place" "$dr_one" "$dr_two"
    check_same "$1"
}
# check_running <when>: the location forgotten, and its check begun on the slowed drive.
check_running() {
    drive_forgotten "$1"
    # Slower than for a move: the check reads the 64 MiB once, and it is cut short in the middle of that.
    wait_for "$roms_wait" slow_disk 150000000 || { bad "$1, the drive is not slowed"; return 1; }
    echo 3 > "$drop_caches"
    check_start "$1" || return 1
    wait_for "$imp_wait" move_begun 0
    case "$mv_said" in "rom-check running "*) pass "$1, the games are being read (${mv_said##* } bytes)" ;; *) bad "$1, the job is '$mv_said', want it running: nothing is cut short"; return 1 ;; esac
}
# check_cut <when> <how it ends> [<added>]: what the job is after it was cut short, the drive fast and in again. It has no more
# problems than a check that was not.
check_cut() {
    expect "$1, the job says so" "$mv_said" "^rom-check finished $2 scan moved=0 bytes_moved=0 problems=[0-$ck_problems] location=$dr_place added=${3:-[01]} "
    check_same "$1"
}
# check_pulled <when> [<added>]: the drive is pulled out while its check runs: the job ends drive-gone, and no game is to blame.
check_pulled() {
    local said since
    since="$(now)"
    ram_pull || { bad "$1, the drive is still listed"; return 1; }
    wait_for "$imp_wait" move_ended
    lost_said "$1" "$since"
    wait_for "$roms_wait" fast_disk
    ram_back "$mv_kind" || return 1
    check_cut "$1" 'failed drive-gone' "${2:-}"
    said="$(job_problems "$mv_job")"
    # By its code: "unreadable" is the reason of others too. A folder that does not read looks empty on FAT.
    if [[ "$said" == "STATE ok "* ]] && ! echo "$said" | grep -vF "/$ck_empty|" | grep -qE '\|(unreadable|not-one-game)$'; then pass "$1, no game is called unreadable"
    else bad "$1, a game of the drive is called unreadable: '$(echo "$said" | tr '\n' ' ')'"; fi
    wait_for "$roms_wait" drive_location_present True
}
# check_steps <the volume's name>
check_steps() {
    local dl_files ck_tree ck_problems=4 mv_job="" mv_said="" mv_one mv_two said
    drive_players "$1" && drive_marked || return
    dl_files="$(drive_files)"
    move_plant || { bad "$unit did not answer after the restart with three games and a location in its index"; return; }
    mv_one="$(move_sums "$coll" "$dr_one")"; mv_two="$(move_sums "$coll" "$dr_two")"
    wait_for "$roms_wait" drive_location_present True
    move_whole "$1, to the drive" "$dr_place" 2 "$dr_one" "$dr_two" || return
    check_beside || { bad "$1, ruya-shell cannot write to the drive"; return; }
    case "$mv_kind" in exfat|vfat) ;; *) ck_problems=5 ;; esac
    ck_tree="$(check_tree)"
    # Without it the service would take each problem of a drive for its pull (ruya-gamedata volume::is_listed).
    if nsenter -t "$(main_pid)" -m test -h "/sys/dev/block/$(stat -c '%Hd:%Ld' "$ram_mp" | tr -d '\r')"; then pass "$1, the service sees the drive's device"
    else bad "$1, the service does not see the drive's device $(stat -c '%Hd:%Ld' "$ram_mp") in /sys/dev/block"; fi

    drive_forgotten "$1, removed"
    expect "$1, removed, its games left the list" "$(move_places "$dr_one")" '^$'
    check_same "$1, removed"
    check_whole "$1, added again" 2 || return
    said="$(job_problems "$mv_job")"
    expect "$1, the id of the console's game is taken" "$said" "^PROBLEM RuyaOS/ROMs/$sys/$dr_other/theirs.nes\|\|failed\|id-taken\$"
    expect "$1, that game is the console's still" "$(move_places "$dr_other")" '^internal$'
    expect "$1, a cut change is left alone" "$said" "^PROBLEM RuyaOS/ROMs/$sys/\.$ck_cut\|\|failed\|unfinished-change\$"
    expect "$1, a folder of no system is told" "$said" '^PROBLEM RuyaOS/ROMs/Photos\|\|unsupported\|unknown-system$'
    expect "$1, an empty folder is told" "$said" "^PROBLEM RuyaOS/ROMs/$sys/$ck_empty\|\|bad-set\|not-one-game\$"
    [ "$ck_problems" = 4 ] || expect "$1, a link is not followed" "$said" "^PROBLEM RuyaOS/ROMs/$sys/$ck_link\|\|[a-z-]+\|link-or-device\$"
    expect "$1, the import helper's user reads a set and changes nothing" \
        "$(probe drive-refuses "$imp_user" "$stage_group" "$ram_mp/RuyaOS/ROMs/$sys/$dr_two" disc.cue | tr -d '\r')" "^HANDED mkdir=EACCES create=EACCES write=EACCES unlink=EACCES read=ok "
    check_whole "$1, asked again" 0 || return

    check_running "$1, cancelled" || { fast_disk; return; }
    expect "$1, CancelJob answers ok" "$(shell_call CancelJob ssb "$mv_job" check true)" '^s "ok"$'
    wait_for "$imp_wait" move_ended
    wait_for "$roms_wait" fast_disk
    check_cut "$1, cancelled" 'cancelled -'
    check_whole "$1, after a cancel" '[12]' || return

    check_running "$1, pulled out" || { fast_disk; return; }
    check_pulled "$1, pulled out" || return
    check_whole "$1, plugged in again" '[12]' plugged || return

    check_running "$1, killed" || { fast_disk; return; }
    systemctl kill -s KILL "$unit"
    wait_for "$roms_wait" fast_disk
    restart_unit || { bad "$1, killed, $unit did not answer after the restart"; return; }
    move_look
    check_cut "$1, killed" 'failed interrupted'
    wait_for "$roms_wait" drive_location_present True
    check_whole "$1, after the service was killed" '[12]' plugged || return

    # All that is left is refused at once, in the moment before the mount of the pulled drive goes.
    many_plant || return
    ck_tree="$(check_tree)"
    check_running "$1, many small games" || { fast_disk; return; }
    check_pulled "$1, many small games, pulled out" '[0-9]+' || return
    check_whole "$1, many small games, plugged in again" '[0-9]+' plugged || return
    many_are "$1, many small games, plugged in again"
}
check_drive_check() {
    echo "--- drive-check: a drive that holds games already is added (ADR-048 A42.11, RUY-2289)"
    on_move_drives check_steps exfat clean
}

# drive-door (RUY-2239, ADR-048 A42.1). The apps' side is vm-platform-check.sh's fixture apps and helpers. That file and this one
# use the same names for other things (dest, work, state), so each dd_* function below runs in a subshell that sourced it
# and the readers of a running instance (lib/vm-flatpak-rt.sh), without which mg_ask takes every app for gone.
# $dd_insts: the instances started, a line each; $dd_up: the apps may be installed.
dd_insts="$work/door-instances"
dd_up=0
# The keys of a ROM record without a region (Platform1.xml, "Entry record"), sorted.
dd_keys=art,available,discs,hashes,header,id,identified,members,system,title
dd_side() { # <function> [<argument>...]: false when it said FAIL
    ( . "${ROMS_PLAT_CHECK:-$here/vm-platform-check.sh}" || { bad "vm-platform-check.sh must be next to this script"; exit 1; }
      . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; exit 1; }   # fp_*: mg_ask's too
      signed_in >/dev/null || { bad "nobody is signed in"; exit 1; }
      "$@"; exit "$fail" ) || { fail=1; return 1; }
}
dd_data() { dirname "$(log_of "$1")"; }
# dd_launch: the apps run and wait at the door, the first with roms.$sys allowed.
dd_launch() {
    local app name
    ro_allow "$appa" A "roms.$sys" || return
    for app in "$appa" "$appb"; do
        name=A; [ "$app" = "$appa" ] || name=B
        runuser -u "$user" -- mkdir -p "$(dd_data "$app")"
        rm -f "$(dd_data "$app")"/step-[123]
        printf '{"system": "%s", "open": "%s", "missing": "%s"}\n' "$sys" "$dr_one" "$(id_of 39)" \
            | runuser -u "$user" -- tee "$(dd_data "$app")/drive.json" >/dev/null
        ro_launch "$app" "$name" || return
        echo "$ro_inst" >> "$dd_insts"
        wait_line "$app" '^drive ready$' 60 || { bad "$name's probe did not get to the door: $(tail -n 3 "$(log_of "$app")" 2>&1 | tr '\n' ' ')"; return; }
    done
}
# dd_step <n> <when> <true|false> <status, count and members>: both apps ask for the game; A lists it as available or not, and
# its OpenRom answers that.
dd_step() {
    local app log line
    for app in "$appa" "$appb"; do
        touch "$(dd_data "$app")/step-$1"
        wait_line "$app" "^step-$1 " 60 || { bad "$2, $app's probe said nothing: $(tail -n 3 "$(log_of "$app")" 2>&1 | tr '\n' ' ')"; return; }
    done
    log="$(log_of "$appa")"
    line="$(grep "^listed-$1 " "$log")"
    [ "$line" = "listed-$1 ok $3 $dd_keys" ] && ok "$2, A's ListRoms has the game with available $3 and no key but a ROM record's" \
        || bad "$2, A's ListRoms: '$line', want 'listed-$1 ok $3 $dd_keys'"
    line="$(grep "^step-$1 " "$log" | sed 's/ *$//')"
    [ "$line" = "step-$1 $4" ] && ok "$2, A's OpenRom of the game: $4" || bad "$2, A's OpenRom of the game: '$line', want 'step-$1 $4'"
    line="$(grep "^missing-$1 " "$log")"
    [ "$line" = "missing-$1 not-allowed" ] && ok "$2, A's OpenRom of an id no entry has: not-allowed" || bad "$2, A's OpenRom of an id no entry has: '$line', want not-allowed"
    line="$(grep -E "^(listed|missing|step)-$1 " "$(log_of "$appb")" | sed 's/ *$//' | paste -sd, -)"
    [ "$line" = "listed-$1 not-allowed,missing-$1 not-allowed,step-$1 not-allowed 0" ] \
        && ok "$2, B, without a grant, is not-allowed for the game as for an id no entry has" || bad "$2, B, without a grant: '$line', want not-allowed three times"
}
# dd_silent: a Resume the door sends now is the first either app hears of it, Lifecycle's own aside.
dd_silent() {
    local app name out
    for app in "$appa" "$appb"; do
        name=A; [ "$app" = "$appa" ] || name=B
        out="$(notify "$(scope_of "$app")" resume 2239)"
        [ "$out" = 's "ok"' ] && wait_line "$app" '^signal org\.ruyaos\.Platform1\.Lifecycle\.Resume 2239$' 30 \
            || { bad "$name did not hear the fence (NotifyLifecycle: $out): $(tail -n 3 "$(log_of "$app")" 2>&1 | tr '\n' ' ')"; continue; }
        out="$(grep '^signal ' "$(log_of "$app")" | grep -v ' org\.ruyaos\.Platform1\.Lifecycle\.' | paste -sd, -)"
        [ -z "$out" ] && ok "no signal told $name that the drive went or came" || bad "$name was told: $out"
    done
}
dd_remove() {
    local app inst
    while read -r inst; do stop_app "$inst" </dev/null || bad "$inst is still in ListRunning 15 s after Stop"; done < <(cat "$dd_insts" 2>/dev/null)
    stop_all
    busctl --system call "$dest" "$opath" "$manage" ClearPermission sss "$pid" "$appa" "roms.$sys" >/dev/null 2>&1
    for app in "$appa" "$appb"; do rm -f "$(dd_data "$app")"/drive.json "$(dd_data "$app")"/step-[123] "$(log_of "$app")"; done
    drop_apps
    rm -f "$dd_insts" "$dd_mgr" "$dd_said"
}
dd_close() { [ "$dd_up" = 0 ] || { dd_up=0; dd_side dd_remove; }; }
# dd_killed: `clean` after a drive-door that was killed ($dd_insts is there from before its apps are installed until
# dd_remove). With nobody signed in the apps go and their instances and key stay as they are.
dd_killed() {
    [ -e "$dd_insts" ] || return 0
    ( . "${ROMS_PLAT_CHECK:-$here/vm-platform-check.sh}" || { bad "vm-platform-check.sh must be next to this script"; exit 1; }
      if signed_in >/dev/null; then dd_remove; else drop_apps; rm -f "$dd_insts"; fail=0; fi
      exit "$fail" ) || fail=1
}
# A Move the ROM Manager asks for (RUY-2290; vm-platform-check.sh manage has what each request of the games on drives judges).
# $dd_mgr: the ROM Manager's instance folder; $dd_said: what its probe has said; the shell's part is root's.
dd_mgr="$work/door-manager"
dd_said="$work/door-said"
dd_manager() {
    local out
    uid="$(id -u "$user")"
    out="$(role_of "$pid")"
    [ "$out" = admin ] || { bad "$pid is '$out': the ROM Manager's requests need the admin vm-goto.ps1 signs in"; return; }
    rm_launch || return
    echo "$inst" >> "$dd_insts"; echo "$dir" > "$dd_mgr"
}
# dd_ask <when>: the ROM Manager asks for a Move of the game to the console and waits for the answer.
dd_ask() {
    rm -f "$dd_said"   # what an earlier request heard is not this one's
    mg_ask "$user" "$(cat "$dd_mgr")" "Move=internal:$dr_one" "response=$mg_wait" > "$dd_said" 2>&1 &
    mg_wait_out "$dd_said" '^manage Move '
    grep -q '^manage Move ok [^ ]' "$dd_said" && ok "$1, the ROM Manager's Move is a request" || bad "$1, the ROM Manager's Move: '$(tail -n 1 "$dd_said")', want ok and a request"
}
# dd_answer <when> <status> [<job>]: that request ends with it, and the ROM Manager hears it.
dd_answer() {
    local req out want
    req="$(sed -n 's/^manage Move ok //p' "$dd_said")"
    out="$(busctl --system call "$dest" "$opath" "$manage" AnswerManage sss "$req" "$2" "${3:-}" 2>&1)"
    [ "$out" = 's "ok"' ] || { bad "$1, AnswerManage $2 ${3:-}: $out"; return; }
    mg_wait_out "$dd_said" '^response '
    want="response $req $2${3:+ $3}"
    out="$(grep '^response ' "$dd_said")"
    [ "$out" = "$want" ] && ok "$1, the ROM Manager hears $2${3:+ and the job}" || bad "$1, the ROM Manager heard '$out', want '$want'"
}
# dd_counts <when> <entries, bytes, need, away, readonly and from>: the shell's CountMove of the game to the console. The game
# of 16 bytes needs a block of the console's XFS for its file, one for its folder, one for the system's and 16 more (RUY-2307).
dd_counts() { expect "$1, CountMove says so" "$(shell_call CountMove 'a{sv}s' 1 ids as 1 "$dr_one" internal)" "^suttuus \"ok\" $2\$"; }
dd_moves() { shell_call Move 'a{sv}ssa{sv}' 1 ids as 1 "$dr_one" internal check 0; }
dd_closed() { mv_said="$(dd_moves)"; [[ "$mv_said" != 'ss "in-use" '* || "$mv_said" == *'withheld: '* ]]; }
# dd_home <when>: the game starts for the console, as soon as the service knows that A, which had it open, ended. The drive is
# slowed: the shell's own card reads the request again when the game has moved and answers it too, without a job, so the
# answer of dd_answer has to come while the job runs, as the shell's does.
dd_home() {
    wait_for "$roms_wait" slow_disk 150000000 || { bad "$1, the drive is not slowed"; return 1; }
    echo 3 > "$drop_caches"
    wait_for "$roms_wait" dd_closed
    mv_job="$(echo "$mv_said" | sed -n 's/^ss "ok" "\(job-[0-9]*\)"$/\1/p')"
    [ -n "$mv_job" ] || { bad "$1, Move answers '$(echo "$mv_said" | head -n 1)', want ok and a job"; return 1; }
}
# dd_homed <when>: that job ends well.
dd_homed() {
    wait_for "$imp_wait" move_ended
    expect "$1, the job ends ok" "$mv_said" '^rom-move finished ok - copy moved=1 bytes_moved=[0-9]+ problems=0 location=internal '
}
drive_door_requests() {
    local sum
    dd_side dd_manager || return
    sum="$(move_sums "$(move_root "$dr_place")" "$dr_one")"
    dd_side dd_ask "refused" || return
    dd_side dd_answer "refused" cancelled || return
    expect "refused, the game is where it was" "$(move_places "$dr_one")" "^$dr_place\$"
    dd_side dd_ask "confirmed" || return
    dd_home "confirmed" && dd_side dd_answer "confirmed" ok "$mv_job" || { fast_disk; return; }
    wait_for "$roms_wait" fast_disk
    dd_homed "confirmed"
    expect "confirmed, the index has the game in the console" "$(move_places "$dr_one")" '^internal$'
    if [ -n "$sum" ] && [ "$(move_sums "$coll" "$dr_one")" = "$sum" ]; then pass "confirmed, the game in the console is whole"; else bad "confirmed, the game in the console is not what it was"; fi
    expect "confirmed, nothing of it is left on the drive" "$(move_sums "$(move_root "$dr_place")" "$dr_one")" '^$'
}
# dd_open_rule: RUY-2307: A runs and has opened the game: the shell's Move is refused, also right after a restart of the service,
# which ruya-platform tells again. Then A ends.
dd_end_a() { stop_app "$(head -n 1 "$dd_insts")" && ok "A is stopped" || bad "A is still in ListRunning 15 s after Stop"; }
dd_open_rule() {
    expect "A has the game open, the move is refused with in-use" "$(dd_moves)" '^ss "in-use" ""$'
    restart_unit || { bad "$unit did not answer after the restart"; return 1; }
    drive_is_there "after the service's restart" || return 1
    expect "after the service's restart, the move is refused with in-use" "$(dd_moves)" '^ss "in-use" ""$'
    dd_side dd_end_a
}
drive_door_steps() {
    local want
    want="ok 1 drive.nes=$(printf ruya-check-drive | sha1sum | cut -d' ' -f1)"
    dd_side dd_launch || return
    dd_side dd_step 1 "with the drive in" true "$want" || return
    dd_counts "with the drive in" "1 16 $((19 * 4096)) 0 0 \"$dr_place\""
    # A pull flushes nothing: what drive_home wrote has to be on the disk.
    sync -f "$ram_mp"
    ram_pull || { bad "the drive that was pulled out is still listed"; return; }
    drive_is_away "pulled out"
    dd_side dd_step 2 "pulled out" false "unavailable 0"
    dd_counts "pulled out" '0 0 0 1 0 ""'
    ram_back exfat || return
    drive_is_there "plugged in again" || return
    dd_side dd_step 3 "plugged in again" true "$want"
    dd_side dd_silent
    dd_open_rule || return
    drive_door_requests
}
check_drive_door() {
    echo "--- drive-door: what a sandboxed app sees of a game on a drive (ADR-048 A42.1, RUY-2239)"
    trap 'dd_close; unplant' EXIT
    dd_up=1
    mkdir -p "$work" && : >"$dd_insts"
    if dd_side setup_apps && drive_started; then
        drive_door_steps
        unplant
    fi
    dd_close
}

# default-app (RUY-1817): the helpers are vm-platform-check.sh's (its ok, bad, pid, work, ...), so the mode runs alone.
# da_chose: the mode stored its own choice for nes, which the clean-up takes back; without it the player's stays. da_port:
# the id part of the port the mode installed (vm-play-check.sh romport), "" when there is none to remove.
da_chose=""
da_port=""
da_lists() { candidates_of "$1" | grep -qF "\"$2\""; }
da_no_app() { [ "$(candidates_of "$1")" = 'saa{sv} "ok" 0' ]; }
da_port_remove() {
    local out
    [ -n "$da_port" ] || return 0
    out="$(bash "$da_play" romport remove "$da_port" 2>&1)" || { bad "the port was not removed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return 1; }
    da_port=""
}
da_clean() {
    stop_all "$image_app"
    da_port_remove
    [ -n "$da_chose" ] || rl_item=""   # rl_clean clears the choices only for an item
    rl_clean
}
# da_asks <label> <entry id> <want HasApp> <want DefaultApp> [<system, default nes>]: the manager's two reads on its own
# connection, and Library1's word on the entry.
da_asks() {
    local out has app root=false
    out="$(mg_ask "$user" "$dir" "HasApp=$2" "DefaultApp=${5:-nes}")"
    has="$(echo "$out" | sed -n 's/^manage HasApp //p')"; app="$(echo "$out" | sed -n 's/^manage DefaultApp //p' | sed 's/ *$//')"
    [ "$has" = "$3" ] && ok "$1: HasApp is $3" || bad "$1: HasApp is '$has' ($(echo $out)), want '$3'"
    [ "$app" = "$4" ] && ok "$1: DefaultApp (chosen, installed, name) is $4" || bad "$1: DefaultApp is '$app' ($(echo $out)), want '$4'"
    out="$(candidates_of "rom:$2")"
    case "$out" in 'saa{sv} "ok" 0') ;; 'saa{sv} "ok" '*) root=true ;; *) root="$out" ;; esac
    [ "$has" = "ok $root" ] && ok "$1: that is what Library1 says of the entry" || bad "$1: HasApp is '$has', Library1's candidates of the entry: $root"
}
check_default_app() {
    local ids one out inst dir sc
    . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; return; }   # fp_*, rt_init
    uid="$(id -u "$user")"
    ids="$(bash "$roms_check" seedids)"; one="${ids#* }"; rl_item="rom:$one"
    out="$(bash "$roms_check" seed 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the seeded nes entries" || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    wait_for "$da_wait" library_knows "$rl_item" && ok "Library1 knows $rl_item" || { bad "Library1 does not know $rl_item: $(candidates_of "$rl_item")"; return; }

    echo "--- the bus: ruya-platform asks Library1 who plays a game, and nothing else of it"
    out="$(as_door busctl --system call "$lsvc" "$lpath" "$lsvc" PlayWithCandidates ss "$pid" system:nes 2>&1)"
    [ "$out" = 'saa{sv} "ok" 0' ] && ok "ruya-platform may call PlayWithCandidates: system:nes, no app" || bad "PlayWithCandidates system:nes as ruya-platform: $out (another nes emulator in the image?)"
    out="$(as_door busctl --system call "$lsvc" "$lpath" "$lsvc" SetPlayWith sssb "$pid" system:nes "$appa" false 2>&1)"
    echo "$out" | grep -qE 'Access denied|AccessDenied' && ok "ruya-platform may not call SetPlayWith (the shell's)" || bad "SetPlayWith as ruya-platform: $out"
    out="$(as_door busctl --system call "$lsvc" "$lpath" "$lsvc" PlayWith ss "$pid" system:nes 2>&1)"
    echo "$out" | grep -qE 'Access denied|AccessDenied' && ok "ruya-platform may not call PlayWith (the shell's)" || bad "PlayWith as ruya-platform: $out"

    echo "--- the ROM Manager asks: no app plays nes"
    put_helpers || { bad "cannot copy the helpers to $helpers"; return; }
    rm_launch || return
    da_asks "no emulator" "$one" "ok false" "ok false false"
    out="$(mg_ask "$user" "$dir" "HasApp=$da_ghost" | sed -n 's/^manage HasApp //p')"
    [ "$out" = "not-found false" ] && ok "HasApp of an id no entry has: not-found" || bad "HasApp of an id no entry has: '$out', want not-found"
    stop_app "$inst" || bad "$image_app ($inst) is still in ListRunning 15 s after Stop"

    echo "--- an emulator of nes is installed"
    emu_systems=nes setup_apps || return
    wait_for "$da_wait" da_lists "$rl_item" "$appa" && ok "Library1 lists the fixture as the entry's candidate" || { bad "Library1 does not list the fixture for $rl_item: $(candidates_of "$rl_item")"; return; }
    rm_launch || return
    da_asks "the only emulator" "$one" "ok true" "ok false true $da_name"
    # Only with the fixture alone: with another emulator of nes a choice of the player's could be stored, and lost.
    out="$(candidates_of system:nes)"
    case "$out" in
    'saa{sv} "ok" 1 '*)
        da_chose=1
        out="$(play_with_as_shell SetPlayWith sssb "$pid" system:nes "$appa" false)"
        [ "$out" = 's "ok"' ] && ok "the player chose it for nes" || bad "SetPlayWith system:nes: $out"
        da_asks "the chosen emulator" "$one" "ok true" "ok true true $da_name" ;;
    *) bad "another app plays nes, the player's choice for it is left alone: $out" ;;
    esac
    stop_app "$inst" || bad "$image_app ($inst) is still in ListRunning 15 s after Stop"
    check_default_port
}
# The port (RUY-1820, ADR-048 A31): a chip8 ROM that only a .play plays, which is vm-play-check.sh rom-door's sample. HasApp
# of the ROM counts the port, DefaultApp of its system does not. Without the built sample the step says SKIP.
check_default_port() {
    local rom id out rc app
    echo "--- a ROM only a port plays"
    [ -f "$da_play" ] || { bad "vm-play-check.sh must be next to this script"; return; }
    [ -f "$c8_hex" ] || { echo "SKIP: the port step: no test ROM text at $c8_hex: copy samples/chip8/rom/test.ch8.hex next to this script"; return; }
    rom="$work/test.ch8"
    c8_rom "$rom" || { bad "the test ROM made from $c8_hex is not $c8_bytes bytes"; return; }
    id="$(bash "$roms_check" seedids chip8)"
    out="$(bash "$roms_check" seed chip8 "$rom" 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the chip8 entry $id" || { bad "the chip8 seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    wait_for "$da_wait" library_knows "rom:$id" || { bad "Library1 does not know rom:$id: $(candidates_of "rom:$id")"; return; }
    da_port=defaultapp
    out="$(bash "$da_play" romport install "$da_port" 2>&1)"; rc=$?
    if [ "$rc" = 2 ]; then da_port=""; echo "SKIP: the port step: $(echo "$out" | sed -n 's/^SKIPPED: //p')"; return; fi
    [ "$rc" = 0 ] || { bad "the port is not installed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    app="$(echo "$out" | tail -n 1)"
    wait_for "$da_wait" da_lists "rom:$id" "$app" && ok "Library1 lists the port $app as the ROM's candidate" || { bad "Library1 does not list $app for rom:$id: $(candidates_of "rom:$id")"; return; }
    rm_launch || return
    da_asks "only a port" "$id" "ok true" "ok false false" chip8
    if da_port_remove; then
        wait_for "$da_wait" da_no_app "rom:$id" || bad "Library1 still lists an app for rom:$id: $(candidates_of "rom:$id")"
        da_asks "the port uninstalled" "$id" "ok false" "ok false false" chip8
    fi
    stop_app "$inst" || bad "$image_app ($inst) is still in ListRunning 15 s after Stop"
}

case "$mode" in
default-app)
    da_wait="$roms_wait"; da_ghost="$ghost"; da_name="Test Platform Emu"   # (emu_metainfo's name)
    da_play="${PLAT_PLAY_CHECK:-$here/vm-play-check.sh}"
    # shellcheck source=vm-platform-check.sh
    . "$here/vm-platform-check.sh" || { echo "FAIL: vm-platform-check.sh must be next to this script"; exit 1; }
    signed_in || exit 1
    stop_all "$image_app"; drop_apps
    trap da_clean EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
    check_default_app
    da_clean; trap - EXIT TERM INT
    left="$(mg_left | tr '\n' ' ')"
    [ -z "$left" ] && ok "the VM is clean: no fixture ref, no $remote remote, no instance runs" || bad "left on the VM after the mode: $left"
    if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi; exit "$fail" ;;
clean) dd_killed; { [ -d "$index_backup" ] || [ -d "$work/ident-backup" ]; } && planted=1; unplant; echo "removed what the check planted"; exit "$fail" ;;
seedart) seed_art; exit 0 ;;
seedids) case "${2:-}" in big) echo "$seed_set $seed_one $seed_big" ;; chip8) echo "$seed_c8${3:+ $seed_c8b}" ;; *) echo "$seed_set $seed_one" ;; esac; exit 0 ;;
seed) seed "${2:-}" "${3:-}" "${4:-}"; if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi; exit "$fail" ;;
check|service|policy|fd|inplace|xdev|import|scan|zips|signature|ntfs|room|progress|access|drive-access|drive-attach|drive-location|drive-change|drive-move|drive-eject|drive-check|drive-door|manage|ident|art) ;;
*) echo "usage: $0 [check|service|policy|fd|inplace|xdev|import|scan|zips|signature|ntfs|room|progress|access|drive-access|drive-attach|drive-location|drive-change|drive-move|drive-eject|drive-check|drive-door|manage|ident|art|default-app|clean|seed|seedids|seedart]"; exit 2 ;;
esac
[ "$mode" = check ] || [ "$mode" = service ] && check_service
[ "$mode" = check ] || [ "$mode" = policy ] && check_policy
[ "$mode" = check ] || [ "$mode" = fd ] && check_fd
[ "$mode" = check ] || [ "$mode" = inplace ] && check_inplace
[ "$mode" = check ] || [ "$mode" = xdev ] && check_xdev
[ "$mode" = check ] || [ "$mode" = import ] && check_import
[ "$mode" = check ] || [ "$mode" = scan ] && check_scan
[ "$mode" = check ] || [ "$mode" = zips ] && check_zips
[ "$mode" = check ] || [ "$mode" = signature ] && check_signature
[ "$mode" = check ] || [ "$mode" = ntfs ] && check_ntfs
[ "$mode" = check ] || [ "$mode" = room ] && check_room
[ "$mode" = check ] || [ "$mode" = progress ] && check_progress
[ "$mode" = check ] || [ "$mode" = access ] && check_access
[ "$mode" = check ] || [ "$mode" = drive-access ] && check_drive_access
[ "$mode" = check ] || [ "$mode" = drive-attach ] && check_drive_attach
[ "$mode" = check ] || [ "$mode" = drive-location ] && check_drive_location
[ "$mode" = check ] || [ "$mode" = drive-change ] && check_drive_change
[ "$mode" = check ] || [ "$mode" = drive-move ] && check_drive_move
[ "$mode" = check ] || [ "$mode" = drive-eject ] && check_drive_eject
[ "$mode" = check ] || [ "$mode" = drive-check ] && check_drive_check
[ "$mode" = drive-door ] && check_drive_door
[ "$mode" = check ] || [ "$mode" = manage ] && check_manage
[ "$mode" = check ] || [ "$mode" = ident ] && check_ident
[ "$mode" = check ] || [ "$mode" = art ] && check_art
if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit "$fail"
