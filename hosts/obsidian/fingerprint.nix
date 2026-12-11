{ config, pkgs, lib, ... }:

# Fingerprint reader (Synaptics 06cb) across suspend/resume.
#
# Split out of power.nix 2026-09-26. This hooks the sleep units, but it is a
# hardware workaround rather than power policy — it was a third of that file
# and buried what power.nix actually decided. Moved verbatim.

{
  # --- Fingerprint reader across suspend/resume -----------------------------
  # fprintd 1.94.5 + Synaptics 06cb:00bd break hyprlock fingerprint auth across
  # sleep in two ways: (a) libfprint sometimes misses the USB device-removed
  # event when the sensor re-enumerates on resume, leaving a stale
  # /net/reactivated/Fprint/Device/N that GetDefaultDevice (g_list_last in
  # manager.c) then hands out — "Device was already claimed"; and (b) hyprlock
  # survives sleep as ONE long-lived process and, on PrepareForSleep(false),
  # gets exactly ONE shot at re-claim + re-start-verify. hyprlock has NO retry
  # (upstream hyprlock #768/#577), so if that single claim fails the reader is
  # dead until you type the password. Debian #979143 tracks the same hardware.
  #
  # PRIOR APPROACH (2026-06-05..08-18) restarted fprintd After= the sleep unit.
  # That fired at the exact moment hyprlock was re-arming: fprintd went down
  # mid-claim, hyprlock's one attempt failed silently, reader stayed dead. The
  # journal shows the tell — healthy resumes log "claimed device / started
  # verifying"; raced resumes are MISSING those two lines. So the old fixup was
  # itself causing a share of the failures it meant to fix.
  #
  # NEW APPROACH — don't race, be tolerant (verified live 2026-08-18):
  #   * fprintd is Type=dbus / BusName=net.reactivated.Fprint with a D-Bus
  #     system-service file, i.e. it AUTO-ACTIVATES on first client contact.
  #     Confirmed: from `inactive`, a single `fprintd-list` call flips it to
  #     `active`. So we don't need it running — hyprlock's own claim spawns it.
  #   * fprintd-presleep: STOP fprintd on the way INTO any sleep, so no stale
  #     instance can survive the USB re-enumeration. Nothing to race on resume.
  #   * fprintd-resume: on the way back up, POLL — kick a fresh activation and
  #     confirm the device is genuinely healthy (exactly one Device, no
  #     "(deleted)" usb fds), retrying for ~10s. Whether hyprlock's claim lands
  #     before or after this, it meets a clean, claimable fprintd. "Keep
  #     trying" replaces "restart once and hope the timing is right."
  # ===========================================================================
  # 2026-11-10 — the resume try-restart KILLS THE COMPOSITOR on Hyprland 0.57.
  # FIXED by turning it off: lock.restart_on_resume = false in
  # /etc/nixos/hyprpower/profile.toml. This supersedes the 2026-10-13 `sleep 2`
  # mitigation below (that delay no longer runs) and rules out "option C"
  # further down: its step (a) kills hyprlock before sleep, also while locked.
  # ===========================================================================
  # SYMPTOM: after a resume, every app gone and a lock screen that takes no
  # input. `ps` shows `Hyprland --watchdog-fd 4 --safe-mode --locked`.
  #
  # TIMELINE (second occurrence; the 15:47 one has the same shape):
  #   17:23:33.30  hypridle after_sleep_cmd: dpms on; sleep 2; try-restart
  #   17:23:35.39  systemd stops the old hyprlock (session locked; its lock
  #                surface is destroyed). Hyprland's last log line:
  #                WARN "SessionLockSurface object remains but surface is
  #                being destroyed???"
  #   17:23:35.63  new hyprlock: "Failed to initialize EGL", "Couldn't bind to
  #                ext-session-lock-v1": compositor already gone. hypridle,
  #                the portals and pipewire lose the display.
  #                start-hyprland restarts it as --safe-mode --locked.
  #
  # WHY THAT STRANDS YOU: start-hyprland (Hyprland 0.57 start/src/main.cpp)
  # passes --safe-mode after any exit that isn't clean, and --locked if it was
  # locked. Safe mode generates a stub config instead of reading hyprland.lua,
  # so misc:allow_session_lock_restore is false and
  # CSessionLockManager::onNewSessionLock refuses every new hyprlock. The
  # session is locked with nothing able to unlock it.
  #
  # CERTAIN: the trigger. Both Hyprland deaths came within ~200ms of hyprlock
  # being stopped while locked, out of 19 such stops across the two sessions
  # (the other 17 survived the same warning).
  # NOT KNOWN: why Hyprland exits. No coredump, no crash report in
  # ~/.cache/hyprland, so it was not SIGSEGV/SIGABRT, which the crash
  # reporter catches. Its stderr goes to tty1, which was overwritten, and
  # hyprland.log is an unflushed std::ofstream that loses its tail. To catch
  # it next time, run start-hyprland with stderr sent to a file.
  #
  # RECOVERY when it happens anyway (from a tty or ssh, as joshua; from a
  # root shell add --machine=joshua@.host to systemctl):
  #   export XDG_RUNTIME_DIR=/run/user/1000
  #   export HYPRLAND_INSTANCE_SIGNATURE=$(ls -t $XDG_RUNTIME_DIR/hypr | head -1)
  #   hyprctl dispatch 'hl.dsp.exit()'   # clean exit -> back to tuigreet
  # Then log in on tty1. Re-enabling lock restore in the safe-mode session
  #   hyprctl eval 'hl.config({ misc = { allow_session_lock_restore = true } })'
  #   systemctl --user restart hyprlock.service
  # does attach a working locker, but the session is still safe mode (no
  # dvorak, no binds), so a clean exit and fresh login is the better route.
  #
  # REVISIT: re-enable restart_on_resume only after checking the Hyprland
  # changelog for a session-lock client-teardown fix, AND after hyprlock gets
  # an fprint re-claim retry (#711/#577), since that would make the restart
  # unnecessary anyway.
  # ===========================================================================
  # 2026-10-13 — locker FROZE after a hibernate resume: finger on the reader
  # before the compositor confirmed the lock. hyprlock bug, unfixed upstream;
  # MITIGATED by `sleep 2` before the resume try-restart (hyprpower). This
  # block is the evidence, the upstream status, and the recovery drill.
  # ===========================================================================
  # SYMPTOM: lock screen up, fingerprint ignored, password "checking" forever.
  # Not the dead-reader failure above — the reader WAS armed and DID match.
  #
  # TIMELINE (journalctl -o short-precise, hyprlock 1747571):
  #   01:13:44.95  kernel: hibernate resume, tasks restarted
  #   01:13:45.13  hypridle after_sleep_cmd: `dpms on; try-restart hyprlock`
  #   01:13:46.67  NEW hyprlock: "Locking session"           (ext_session_lock)
  #   01:13:46.76  NEW hyprlock: "fprint: started verifying"  (+90ms)
  #   01:13:47.04  "fprint: handling status verify-match"     (+280ms: finger
  #                was already on the sensor from the wake-up touch)
  #   01:13:47.04  WARN "Unlock called, but not locked yet"   <- DROPPED
  #   01:13:47.22  "onLockLocked called"                      (compositor ack)
  #   01:13:55.06  password typed: pam_unix "conversation failed" /
  #                "auth could not identify password"; nothing after this.
  #
  # MECHANISM (read from hyprlock v0.9.6 source, not inferred):
  #   fadeOutAndUnlock() sets m_fadeOutOrTerminate = true FIRST, then returns
  #   if !locked (upstream #661, meant for dpms-off during grace). Nothing ever
  #   clears the flag and onLockLocked() never re-checks it. The PAM thread is
  #   parked in waitForInput(); the password submit wakes it, conv() sees
  #   isFadingOutOrTerminating() and returns PAM_CONV_ERR, auth() fails, and
  #   the thread loop hits the same check and RETURNS without enqueueFail —
  #   m_bBlockInput stays true, so checkWaiting() blocks all input forever.
  #   The main loop is fine (its futex wait is the 5s idle), so this is a
  #   locker with no auth thread, not a deadlock.
  #
  # UPSTREAM (checked 2026-10-13 against GitHub directly): v0.9.6 is the
  #   latest release; main is 0.9.6 + #1059 (PAM terminate deadlock) + a gcc
  #   bump, and onLockLocked() is unchanged there. No issue or PR covers this
  #   race. Relatives, none of which fix it: #661 (introduced the drop),
  #   #1074 (open: a SUCCESSFUL fingerprint unlock aborts PAM and lands in
  #   faillock; rapid relock gets AlreadyInUse), #1053/#1055 (hang at exit,
  #   fixed by #1059), #1065 (open PR, moves fade-IN into onLockLocked).
  #   The real fix is ~10 lines: onLockLocked() should run the pending
  #   fade-out when m_fadeOutOrTerminate is already set. Not carried as a
  #   local patch by choice; file it upstream instead.
  #
  # WHY THIS CONFIG REACHES IT: the after_sleep try-restart (path 3 below)
  # starts a FRESH instance at the exact moment a finger is on the reader. A
  # fresh instance arms fprintd ~90ms after sending the lock request, inside
  # the ~170ms window before the compositor's `locked`. The long-lived paths
  # (lock_cmd / before_sleep_cmd) are confirmed locked long before any touch.
  #
  # MITIGATION: hyprpower now emits `sleep 2` ahead of the try-restart in
  # after_sleep_cmd (policy.py, general()). The wake-up touch is over by
  # then, so the fresh instance's verify window is empty. It shrinks the
  # race rather than closing it, and the reader is dark for those 2s after
  # resume. Revisit when a hyprlock release changes onLockLocked().
  #
  # RECOVERY DRILL (worked 2026-10-13, no reboot):
  #   1. Ctrl+Alt+F2, log in on the tty.
  #   2. `systemctl --user restart hyprlock.service` (as joshua; from a root
  #      shell add `--machine=joshua@.host`). misc:allow_session_lock_restore
  #      is on, so the new instance attaches to the surviving lock surface.
  #      Do NOT launch `hyprlock` by hand with a borrowed env: it comes up
  #      outside the login session (fprintd reports "No fingerprints enrolled"
  #      for it) and hypridle's next idle tick starts a SECOND one through the
  #      unit, and input then goes to whichever one is not drawing.
  #   3. Ctrl+Alt+F1 IMMEDIATELY and stay there. The fade-out that releases
  #      the lock is driven by frame callbacks, which stop while another VT is
  #      active — a successful fingerprint/SIGUSR1 from tty2 looks "hung"
  #      until you switch back. (This is also why `pkill -USR1 hyprlock`
  #      from tty2 "did nothing" on the first attempt.)
  # ===========================================================================
  # DEFERRED — "option C": collapse the three hyprlock start paths into one
  # ===========================================================================
  # CORRECTION 2026-10-13: steps (a)+(b) as written do not deliver what (b)
  # promises. `Restart=always, RestartSec=0` respawns hyprlock the instant the
  # presleep stop kills it — i.e. still BEFORE the machine sleeps, since the
  # user manager is not ordered against sleep.target. The result is again one
  # long-lived instance across suspend with the single-shot re-claim problem
  # (b) exists to avoid. A real fresh-after-resume instance needs the start to
  # be triggered post-thaw (what path 3 does today). Re-plan before doing this.
  # ===========================================================================
  # IMPLEMENT THIS IF the lock-screen gap is still objectionable after the
  # InhibitDelayMaxSec=1 change above. Measure first: compare
  #   journalctl | grep -E "Started Hyprlock|Locking session"
  # A remaining ~5s gap means upstream hyprlock #543 (the blocking fprintd
  # `Claim`) is the only thing left, and that is what this addresses.
  #
  # WHAT IS WRONG TODAY
  # hyprlock gets started three different ways, with no coordination:
  #   1. hypridle lock_cmd        -> systemctl --user start hyprlock.service
  #   2. hypridle before_sleep_cmd -> loginctl lock-session -> (1) again
  #   3. hypridle after_sleep_cmd  -> systemctl --user try-restart hyprlock
  # Path 3 exists solely to RE-ARM THE FINGERPRINT READER on resume, because
  # hyprlock 0.9.6 has no fprint re-claim retry (upstream #711/#577): an
  # instance that lived across suspend gets exactly one claim attempt and
  # fails silently. See the fprintd comment block below for that history.
  #
  # The cost of path 3 is that on resume there are briefly TWO hyprlock
  # instances. Observed 2026-08-24 12:58: the OUTGOING instance (388391) fired
  # a last `Claim` at fprintd from an already-dead D-Bus connection, fprintd
  # sat in a failing authorization round-trip against that ghost
  # ("NameHasNoOwner"), and that blocked fprintd's own shutdown — which in
  # turn blocked `systemctl restart fprintd` inside fprintd-resume, stretching
  # a normally-1.1s service to 10.98s. The incoming instance (388641) then sat
  # waiting on a reader that was not claimable yet.
  #
  # WHAT TO DO INSTEAD
  # Kill the old instance BEFORE sleep rather than restarting it after, so the
  # ghost-claim window never exists:
  #   a. Add hyprlock to the fprintd-presleep stop list (or add a sibling
  #      hyprlock-presleep user service ordered Before=systemd-suspend.service)
  #      so the pre-suspend instance is gone while the session is still sane.
  #   b. Set Restart=always + RestartSec=0 on systemd.user.services.hyprlock
  #      (home.nix ~line 73; currently Restart=on-failure) so systemd brings a
  #      FRESH instance straight back up. A fresh instance claims + starts
  #      verifying within ~1s every time — verified across every "Started
  #      Hyprlock" in the journal.
  #   c. Then DELETE the try-restart from after_sleep_cmd (hyprpower
  #      generates hypridle.conf), leaving only the dpms-on dispatch.
  #      Path 3 disappears; only paths 1/2 remain, and they are the same path.
  #
  # WHY NOT JUST DELETE PATH 3 (option "B")
  # Because (a) and (b) are what preserve the fingerprint. Removing the
  # try-restart on its own reintroduces exactly the silent-fingerprint-failure
  # regression documented in the fprintd block below and in the
  # fprintd_resume_workaround memory note. Do NOT do c without a and b.
  #
  # RISK / VERIFICATION
  # This touches the lock path, so a mistake means either no lock screen on
  # resume (security) or no fingerprint (annoyance). Verify across at least 3
  # suspend/resume cycles AND one lid-close cycle:
  #   - a lock surface is present immediately on wake (never a bare desktop),
  #   - hyprlock logs "fprint: claimed device" + "started verifying" within ~1s,
  #   - the start->"Locking session" gap is under ~1s,
  #   - no "Authorization denied ... NameHasNoOwner" from fprintd.
  # Keep the previous generation bootable while testing.
  #
  # ALTERNATIVE THAT MAKES THIS MOOT: if hyprlock ever ships the #543 fix
  # (blocking `Claim` moved off the event loop / into a thread — merged as
  # #544 but unreleased as of v0.9.6, 2026-07-18), bump the package and
  # re-measure before implementing any of the above.
  # ===========================================================================

  # --- hyprlock PAM: no pam_fprintd (hyprlock claims fprintd natively) -------
  # ROOT CAUSE, found 2026-08-28 15:00: hyprlock was claiming the fingerprint
  # device TWICE, from two independent D-Bus clients inside the SAME process,
  # and they raced each other:
  #   1. pam_fprintd — first `auth` module in /etc/pam.d/hyprlock. hyprlock's
  #      startup calls g_pAuth->start(), which runs the PAM stack, so
  #      pam_fprintd claims the device and starts verifying on ITS connection.
  #   2. hyprlock's own fprint code (fingerprint:enabled = true in
  #      hyprlock.conf) — claims on a DIFFERENT connection moments later and
  #      loses:
  #        15:00:29.327 hyprlock: PAM: Place your right index finger  (1 wins)
  #        15:00:29.775 hyprlock: could not claim device, [AlreadyInUse] (2 loses)
  #      hyprlock's own handler then believes it has no device, which produces
  #      the contradictory pair seen on every bad resume: VerifyStop ->
  #      "Device already in use by another user" while VerifyStart -> "Device
  #      was not claimed before use". The reader sits armed-but-unusable until
  #      PAM's 30s "Verification timed out". On 2026-08-28 that locked the
  #      session for 3min13s.
  #
  # WHY THIS SURFACED ONLY AFTER a86c535: the old fprintd-resume did an
  # unconditional `systemctl restart fprintd`, which happened to tear the
  # daemon down BETWEEN the two claims, so claim 2 landed on a fresh daemon.
  # The double-claim was always there; the restart was masking it with a race
  # (while causing its own failures — see the fprintd-resume comment below).
  #
  # RULED OUT by direct test, do not re-chase: fprintd DOES release a claim
  # when the claiming peer dies (it calls g_bus_watch_name /
  # _fprint_device_client_vanished; verified live — a claim taken by a
  # short-lived `busctl` is already gone once that process exits). So this was
  # never a stale claim orphaned by the outgoing hyprlock instance; the
  # competitor is inside the NEW process.
  #
  # FIX: drop pam_fprintd from hyprlock's stack and let hyprlock's native
  # fingerprint support be the single claimant. hyprlock.conf already has
  # `fingerprint:enabled = true` plus ready/present/retry messages, so this
  # keeps the per-touch UI feedback; it is pam_fprintd that is redundant here.
  # Bonus: pam_fprintd is also what made g_pAuth->start() block on a COLD
  # fprintd D-Bus activation during startup, which is the other half of the
  # blank-lock-screen delay.
  #
  # NOTE this is hyprlock ONLY. `sudo`, login, greetd etc. keep pam_fprintd.
  security.pam.services.hyprlock.fprintAuth = false;

  # hyprlock 0.9.7 re-arms the reader on wake only if `verifying` is false, but
  # nothing clears it when sleep starts. So an instance that had claimed the
  # reader before sleep (idle lock, or any second resume) never re-claims, and
  # the fprintd-presleep stop has already killed its claim. Journal 2026-11-20:
  # 7/7 such resumes came back with a dead reader. The patch drops the
  # device on sleep so the wake handler claims fresh, which is what
  # restart_on_resume used to do by killing hyprlock (now off, see above).
  nixpkgs.overlays = [
    (final: prev: {
      hyprlock = prev.hyprlock.overrideAttrs (o: {
        patches = (o.patches or [ ]) ++ [ ./hyprlock-fprint-resume.patch ];
      });
    })
  ];

  systemd.services.fprintd-presleep = {
    description = "Stop fprintd before sleep so no stale device survives resume";
    wantedBy = [
      "systemd-suspend.service"
      "systemd-hibernate.service"
      "systemd-hybrid-sleep.service"
      "systemd-suspend-then-hibernate.service"
    ];
    before = [
      "systemd-suspend.service"
      "systemd-hibernate.service"
      "systemd-hybrid-sleep.service"
      "systemd-suspend-then-hibernate.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      # `stop` is a no-op if it is already inactive (the common case, since it
      # is D-Bus-activated and idles off). --no-block would let sleep proceed
      # before the stop completes, so stay blocking here.
      ExecStart = "${pkgs.systemd}/bin/systemctl stop fprintd.service";
    };
  };

  systemd.services.fprintd-resume = {
    description = "Poll fprintd back to a healthy claimable state after resume";
    wantedBy = [
      "systemd-suspend.service"
      "systemd-hibernate.service"
      "systemd-hybrid-sleep.service"
      "systemd-suspend-then-hibernate.service"
    ];
    after = [
      "systemd-suspend.service"
      "systemd-hibernate.service"
      "systemd-hybrid-sleep.service"
      "systemd-suspend-then-hibernate.service"
    ];
    # Do NOT let this block a shutdown. 2026-09-01: pressing power during the
    # resume window was REFUSED, twice, with
    #   "Transaction for poweroff.target/start is destructive
    #    (fprintd-resume.service has 'start' job queued, but 'stop' is
    #    included in transaction)"
    # because this unit is ordered inside the sleep transaction and was still
    # running 26s in. systemd will not break a queued start job for a
    # poweroff, so the machine silently ignored the power button. This is a
    # best-effort fixup for a fingerprint reader: it must never outrank the
    # user asking the machine to turn off.
    #   - TimeoutStartSec bounds how long it can RUN (see below).
    #   - Conflicts/Before shutdown.target let a poweroff preempt it cleanly
    #     rather than deadlocking the transaction.
    #
    # DO NOT reintroduce JobTimeoutSec here. It was set to 30 and it broke
    # every hibernate resume (4/4 between 2026-09-04 and 2026-09-06; 9/9
    # suspends were fine). JobTimeoutSec bounds how long the job may sit in
    # the QUEUE, not how long the script runs, and the clock keeps ticking
    # while the machine is hibernated:
    #   23:32:10  job enqueued as part of the sleep transaction
    #             ("Starting System Hibernate..." comes AFTER this)
    #   23:37:17  kernel thaws -> job is already 5m old -> instantly killed
    #             "Job fprintd-resume.service/start timed out"
    # The script never executed at all -- it logged nothing on those boots.
    # Suspend escaped this because systemd only queues the resume job on
    # wake there (observed "Starting Poll..." at 21:17:42 after a 23min S3),
    # so a long suspend was harmless while a 92s hibernate was fatal.
    unitConfig = {
      # Yield to shutdown instead of contradicting it.
      Conflicts = [ "shutdown.target" ];
      Before = [ "shutdown.target" ];
    };

    serviceConfig = {
      Type = "oneshot";
      # Belt and braces: if the script ever wedges (a blocking D-Bus
      # activation did stall it 40s on 2026-09-01), kill it rather than let it
      # linger as a queued job that blocks poweroff.
      #
      # This is TimeoutStartSec, not RuntimeMaxSec: systemd ignores
      # RuntimeMaxSec on Type=oneshot and said so on every boot --
      # "RuntimeMaxSec= has no effect in combination with Type=oneshot.
      # Ignoring." -- so the wedge guard was never actually armed. For a
      # oneshot, TimeoutStartSec is the knob that bounds ExecStart, and
      # unlike JobTimeoutSec it only starts counting once the script really
      # begins, so hibernating for an hour costs it nothing.
      TimeoutStartSec = 25;
      # POLL FIRST, restart only if actually unhealthy. Rewritten 2026-08-27
      # after this service was caught DESTROYING hyprlock's fingerprint claim.
      #
      # ROOT CAUSE (evidenced, two resumes 2026-08-26 11:50 and 2026-08-27 01:30):
      # hyprlock's startup calls g_pAuth->start() BEFORE it logs "Running on
      # Hyprland", and /etc/pam.d/hyprlock has pam_fprintd as the FIRST auth
      # module. So every lock synchronously D-Bus-activates net.reactivated.Fprint
      # during startup. fprintd-presleep leaves fprintd stopped across suspend,
      # so on resume that activation is a COLD start — and it queues behind the
      # unconditional `systemctl restart fprintd` this service used to issue.
      # Result: hyprlock blocked ~4.3s in PAM (blank lock screen), and then the
      # restart tore the daemon down at the exact moment hyprlock claimed it:
      #   01:30:45.634 hyprlock: fprint: using device path .../Device/0
      #   01:30:45.649 fprintd:  Deactivated successfully
      #   01:30:45.651 hyprlock: could not claim device, [NoReply]
      #                          Remote peer disconnected
      # (At 11:50 the claim SUCCEEDED and was destroyed 1ms later —
      # "User destroyed open device! Not cleaning up properly!". Same cause,
      # 15ms difference in outcome.) Both times this service then reported
      # "fprintd healthy after 1 poll(s)", because it measured daemon health
      # and not whether it had just invalidated somebody's claim.
      #
      # TWO CHANGES:
      #  1. PRE-WARM. Activate fprintd immediately via a cheap `fprintd-list`
      #     so it is already running when hyprlock's PAM stack asks ~4s later.
      #     A cold D-Bus activation measured 373ms standalone; the damage came
      #     from it queueing behind a restart, not from the activation itself.
      #  2. RESTART ONLY IF UNHEALTHY. The health check below already detects
      #     precisely the stale-device case the restart was written for, so
      #     run it FIRST and keep the restart as the repair path rather than
      #     the default path. On both observed resumes fprintd was healthy, so
      #     this makes the common case a no-op and the claim survives.
      #
      # Healthy == exactly one "Device at ..." line AND no "(deleted)" usb fds
      # lingering in the fprintd process. Restart at most ONCE (never in a
      # loop: that trips systemd's StartLimit — "start attempted too often").
      #
      # PATH must include gnugrep + coreutils explicitly — writeShellScript does
      # not inherit a login PATH, and procps does NOT provide grep.
      ExecStart = pkgs.writeShellScript "fprintd-resume" ''
        set -u
        PATH=${pkgs.systemd}/bin:${pkgs.fprintd}/bin:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin:${pkgs.procps}/bin

        # Clear any StartLimit state left over from prior churn so that IF we
        # do need the repair restart below, it is allowed to run.
        systemctl reset-failed fprintd.service 2>/dev/null || true

        # check_health: echoes "ok" when fprintd presents exactly one device and
        # holds no stale (deleted) usb fds. `fprintd-list` is itself a D-Bus
        # client, so calling it ACTIVATES fprintd if it is not running — that is
        # the pre-warm (change 1) as well as the probe.
        check_health() {
          out=$(fprintd-list joshua 2>/dev/null || true)
          ndev=$(printf '%s\n' "$out" | grep -c 'Device at' || true)
          pid=$(pidof fprintd 2>/dev/null || true)
          zombies=0
          if [ -n "$pid" ]; then
            zombies=$(ls -l /proc/"$pid"/fd/ 2>/dev/null | grep -c 'usb.*(deleted)' || true)
          fi
          [ "$ndev" = "1" ] && [ "$zombies" = "0" ] && echo ok
        }

        # PRE-WARM + FIRST CHECK. Do this before considering any restart: on a
        # healthy resume this is the whole job, fprintd ends up warm for
        # hyprlock's PAM activation, and nothing is torn down underneath it.
        if [ -n "$(check_health)" ]; then
          echo "fprintd healthy on first check (pre-warmed, no restart needed)"
          exit 0
        fi

        # Not healthy: give a slow USB re-enumeration a chance to settle before
        # escalating to the disruptive repair.
        for i in $(seq 1 6); do
          sleep 0.5
          if [ -n "$(check_health)" ]; then
            echo "fprintd healthy after $i poll(s) without restart"
            exit 0
          fi
        done

        # REPAIR PATH (was previously the default): a genuinely stale instance
        # survived resume. Restart ONCE, then poll again.
        echo "fprintd still unhealthy after pre-warm polls; restarting once"
        systemctl restart fprintd.service || true
        for i in $(seq 1 14); do
          sleep 0.5
          if [ -n "$(check_health)" ]; then
            echo "fprintd healthy $i poll(s) after repair restart"
            exit 0
          fi
        done
        echo "fprintd not confirmed healthy after repair; leaving to on-demand activation"
        exit 0
      '';
    };
  };
}
