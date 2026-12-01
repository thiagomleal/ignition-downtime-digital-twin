# Report view: Designer reference

What lives in the Designer (event scripts, message handlers, custom properties, bindings and
layouts) around the Project Library script `report`. The library itself is described in
`Jython - Script\report.py`; this file is organized by the same sections.

These settings live only in the Designer, so this file must be kept in step with it by hand.

## Section 1: Date and number helpers

No Designer parts: these functions are only called by the other sections.

## Section 2: Report period and summary

### Event scripts

    Used by (event scripts and bindings inside the Report view, not in the Project Library):

      Btn24h, Btn7d, Btn30d  onActionPerformed:
          start, end = report.last_hours(24)      # 168 for Btn7d, 720 for Btn30d
          self.view.custom.periodStart = start
          self.view.custom.periodEnd = end
          self.view.custom.quickHours = 24        # 168 for Btn7d, 720 for Btn30d (2026-12-01)

      Btn24h, Btn7d, Btn30d  props.primary (Expression, 2026-12-01; Btn24h no longer primary by hand):
          {view.custom.quickHours} = 24           # 168 for Btn7d, 720 for Btn30d
        The last clicked button is blue. It stays blue after the dates are edited or a filter is
        imported (accepted: kept simple, loadFilter does not clear quickHours).

      Report view onStartup (on the view node, not root; runs on every opening, also after a refresh;
      full script as in the Designer, copied 2026-11-19):
          start, end = report.last_hours(24)
          self.custom.periodStart = start         # in a view event, self is the view
          self.custom.periodEnd = end
          self.custom.quickHours = 24             # LAST 24 HOURS blue on opening (2026-12-01)
          self.custom.exclStart = start           # exclusion inputs start at the report period
          self.custom.exclEnd = end
          self.custom.exclusions = []             # exclusion list starts empty
          self.custom.exclMessage = ""            # no message until ADD rejects something
          plant, lines = report.empty_summary()
          self.custom.plant = plant
          self.custom.lines = lines
          self.custom.runStart = None
          self.custom.runEnd = None
        (runStart / runEnd = None added 2026-11-19: they are persistent, and values saved with the
        view made the downtime log show on opening without RUN)

      BtnRun  onActionPerformed (the only control that runs the report query; exclusions 2026-11-16):
          view = self.view
          plant, lines = report.run_summary(view.custom.periodStart, view.custom.periodEnd, view.custom.exclusions)
          view.custom.plant = plant
          view.custom.lines = lines

(BtnRun has two more lines for the downtime log; see Section 5.)

### View custom properties

    View custom properties (NON-PERSISTENT: not saved with the view, so each opening starts fresh;
    exception: runStart / runEnd are persistent, value null, see the Downtime log section):

      periodStart / periodEnd  bound bidirectionally to InputStart / InputEnd props.value
                               (InputStart / InputEnd props.format = MMM D, YYYY HH:mm, 2026-11-17:
                               moment.js, HH = 24-hour clock, matching the list and the IMPORT
                               dropdown; format changes the display only, value stays epoch ms)

      plant                    object from empty_summary / run_summary

      lines                    array, one entry per line (fed to the LineCards repeater)

      exclStart / exclEnd      bound to the two exclusion Date Time Inputs (ExclInputs)

      exclusions               array, the working exclusion list (line_id, line_label, start, end)

      exclMessage              text, the last ADD error ("" = none)

      quickHours               number, hours of the last period button clicked (24 / 168 / 720);
                               drives the buttons' props.primary (2026-12-01)

### PlantCard bindings

    Expression bindings that read view.custom.plant (PlantCard):

      LblPlantPrc.props.text:
          if(isNull({view.custom.plant.uptime_pct}), "--.-%",
             numberFormat({view.custom.plant.uptime_pct}, "0.0") + "%")

      BarPlant.props.value:
          coalesce({view.custom.plant.uptime_pct}, 50)         # 50 = placeholder before the first Run

      LblPlantRun.props.text:
          if(isNull({view.custom.plant.run_h}), "Running -- line-h",
             "Running " + numberFormat({view.custom.plant.run_h}, "#,##0.0") + " line-h")

      LblPlantDown.props.text:
          if(isNull({view.custom.plant.down_h}), "Down -- line-h",
             "Down " + numberFormat({view.custom.plant.down_h}, "#,##0.0") + " line-h")

      Plant hours are line-hours: the sum over all counted lines (10 lines x 24 h = 240 line-h),
      as in the original downtime system; the line cards show each line's own hours.

      isNull, not try(): a missing path gives Bad quality, which try() does not catch; empty_summary
      keeps every key present so the paths always exist.

### Line cards

    Line cards (added 2026-11-12):

      LineCards (Flex Repeater in Report root, below PlantCard):
          path LineCard; instances bound (Property) to view.custom.lines
          direction column, wrap nowrap, alignItems stretch: one full-width card per row (phone first)
          useDefaultViewWidth false (width from stretch, no side scrollbar)
          useDefaultViewHeight true (each card = LineCard defaultSize height)
          elementPosition grow 0, shrink 0, basis auto; position.shrink 0 on the repeater itself,
          so it takes the height of all its cards and the page scrolls, not the repeater

      LineCard (embedded view, no page URL). Root column, classes "Card Spaced":
          LineHeader  row, space-between, center: LblLine (LineTitle), LblLinePrc (LineValue)
          BarLine     Progress Bar, bar #8FBEE0, track #83878C, basis 20px
          LineHours   row, space-between: LblLineRun (LineRun), LblLineDown (LineDown)

        Params (all input, default null): line_id, line_num, status, uptime_pct, run_h, down_h,
          run_hm, down_hm. The repeater fills them by name from each lines entry; a key with no
          param of the same name is ignored. Null defaults: a missing value shows a placeholder,
          never fake data.

        Bindings (Expression):

          LblLine.props.text (status added 2026-12-01, e.g. "L-03 (PARTIAL)"; nothing for normal):
                                  if(isNull({view.params.line_num}), "L---",
                                     "L-" + numberFormat({view.params.line_num}, "00")
                                     + if(isNull({view.params.status}) || {view.params.status} = "normal", "",
                                          " (" + upper({view.params.status}) + ")"))

          LblLinePrc.props.text:  if(isNull({view.params.uptime_pct}), "--.-%",
                                     numberFormat({view.params.uptime_pct}, "0.0") + "%")

          BarLine.props.value:    coalesce({view.params.uptime_pct}, 50)

          LblLineRun.props.text:  coalesce({view.params.run_hm}, "--")

          LblLineDown.props.text: coalesce({view.params.down_hm}, "--")

        line_id, run_h and down_h are not shown yet; line_id is meant for the downtime
        log (step 6). status is shown in LblLine (2026-12-01). The bar stays visible on excluded
        and no-data lines (50% placeholder), by decision.

      Style classes (Style editor): LineTitle, LineValue, LineRun, LineDown (monospace numbers;
        colours to be finished later).

## Section 3: Exclusion tool

    Exclusion tool (ExclusionCard in Report root; built 2026-11-13 to 2026-11-16):

      DdExclLine  Dropdown, single selection; props.value NOT persistent.
          props.options: Query binding Lines/ListLines (polling off, Return Format Dataset)
          + Script transform:  return report.line_options(value)

      ExclInputs  the two exclusion Date Time Inputs, bound to view.custom.exclStart / exclEnd;
          props.format = MMM D, YYYY HH:mm (same as InputStart / InputEnd, 2026-11-17)

      BtnAdd  onActionPerformed: calls report.add_exclusion(view.custom.exclusions,
          DdExclLine.props.options, DdExclLine.props.value, view.custom.exclStart,
          view.custom.exclEnd) and writes the result back to view.custom.exclusions and
          view.custom.exclMessage

      LblExclMsg  (red) props.text:        coalesce({view.custom.exclMessage}, "")
                  position.display:        len(coalesce({view.custom.exclMessage}, "")) > 0

      ExclList  Flex Repeater: path ExclRow; instances bound (Property) to view.custom.exclusions;
          direction column; useDefaultViewWidth false, useDefaultViewHeight true;
          elementPosition grow 0; position.basis auto

      LblExclEmpty  props.text "No exclusions added yet."
                  position.display:        len(coalesce({view.custom.exclusions}, "")) = 0
          (the expression language has no [] literal, so "" stands in for an empty list)

      ExclButtons  Flex Container, column, basis auto:
          ExclRunBox   BtnRun (grow 1)
          ExclFileBox  row, class Spaced: BtnImport, BtnExport, BtnClearAll (grow 1 each);
                       Import and Export are described in Section 4

      BtnClearAll  onActionPerformed:
          self.view.custom.exclusions = []
          self.view.custom.exclMessage = ""

      ExclusionCard message handler "removeExclusion" (Listen Scope: Page only):
          exclusions = report.remove_exclusion(
              self.view.custom.exclusions,
              payload["line_id"],
              payload["start"]
          )
          self.view.custom.exclusions = exclusions
          self.view.custom.exclMessage = ""

      ExclRow (embedded view, no page URL). Params (input, default null): line_id, line_label,
        start, end. defaultSize height 36. Root row, alignItems center, class Spaced:

          LblExclRowLine   class LineTitle, shrink 0, style marginRight 12px;
                           props.text: coalesce({view.params.line_label}, "L---")

          LblExclRowRange  grow 1; props.text: Expression Structure binding
                           start = {view.params.start}, end = {view.params.end},
                           zone = {session.props.timeZoneId}
                           + Script transform:
                           return report.exclusion_text(value["start"], value["end"], value["zone"])

          BtnExclRemove    basis 36px, shrink 0, icon material/close; onActionPerformed:
                           system.perspective.sendMessage("removeExclusion",
                               payload={"line_id": ..., "start": ...}, scope="page")
                           (the row cannot change the Report view's list, so it asks the
                           ExclusionCard handler to do it)

## Section 4: Saved filters (EXPORT / IMPORT)

### Export

    Export (built 2026-11-16 to 2026-11-17):

      BtnExport  props.enabled (only a logged-in Supervisor):
          if(coalesce({session.props.auth.authenticated}, false),
             {session.props.auth.user.roles[0]} = "Supervisor", false)
        onActionPerformed: system.perspective.openPopup("exportFilter", "ExportFilter",
          params={"period_start": view.custom.periodStart, "period_end": view.custom.periodEnd,
                  "exclusions": view.custom.exclusions},
          title="Export filter", showCloseIcon=True, modal=True)

      ExportFilter (popup view, no page URL). defaultSize 360 x 200. Root column, classes "Card Spaced".
        Root props.style.padding 0px 12px 12px 12px (2026-12-01: side margin)
        Params (input, default null): period_start, period_end, exclusions
        Custom: filterName, message (both empty)

          LblExportTitle  "EXPORT FILTER", class CardTitle

          TxtFilterName   placeholder "Filter name"; props.text bound bidirectionally to view.custom.filterName

          LblExportMsg    props.text:        coalesce({view.custom.message}, "")
                          position.display:  len(coalesce({view.custom.message}, "")) > 0

          ExportButtons   row, class Spaced, basis auto:

            BtnSave    (primary) onActionPerformed:
                view = self.view
                view.custom.message = ""
                try:
                    report.export_filter(self.session, view.custom.filterName,
                        view.params.period_start, view.params.period_end, view.params.exclusions)
                except report.FilterError, error:      # a problem the user can fix: show it
                    view.custom.message = unicode(error)
                    return
                except:                                # anything else: details already logged
                    view.custom.message = "Saving failed. Ask the administrator to check the Gateway log."
                    return
                system.perspective.closePopup("exportFilter")

            BtnCancel  built-in Popup action Close, Identifier exportFilter (typed, not browsed)

### Import

    Import (built 2026-11-17; open to everyone, even when not logged in: it only reads):

      BtnImport  (always enabled) onActionPerformed:
          system.perspective.openPopup("importFilter", "ImportFilter",
              title="Import filter", showCloseIcon=True, modal=True)

      ImportFilter (popup view, no page URL; made from a copy of ExportFilter). defaultSize 360 x 200.
        Root column, classes "Card Spaced". No params.
        Root props.style.padding 0px 12px 12px 12px (2026-12-01: side margin)
        Custom: filterId (null), message (empty)

          LblImportTitle  "IMPORT FILTER", class CardTitle

          DdFilter        Dropdown; props.placeholder.text "Choose a filter"
                          props.options: Query binding Filters/ListFilters (polling off, Return Format
                          Dataset) + Script transform:
                              return report.filter_options(value, self.session.props.timeZoneId)
                          props.value: Property binding, bidirectional, view.custom.filterId
                          (the query runs each time the popup opens, so new filters are listed)

          LblImportMsg    props.text:        coalesce({view.custom.message}, "")
                          position.display:  len(coalesce({view.custom.message}, "")) > 0

          ImportButtons   row, class Spaced, basis auto:

            BtnLoad    (primary) onActionPerformed:
                view = self.view
                view.custom.message = ""
                try:
                    start, end, exclusions = report.load_filter(view.custom.filterId)
                except report.FilterError, error:      # nothing chosen / filter deleted: show it
                    view.custom.message = unicode(error)
                    return
                except:                                # anything else: details already logged
                    view.custom.message = "Loading failed. Ask the administrator to check the Gateway log."
                    return
                system.perspective.sendMessage("loadFilter",
                    payload={"start": start, "end": end, "exclusions": exclusions}, scope="page")
                system.perspective.closePopup("importFilter")

            BtnCancel  built-in Popup action Close, Identifier importFilter (typed, not browsed)

      ExclusionCard message handler "loadFilter" (Listen Scope: Page only; the popup is a separate
        view, so it cannot write the Report view's properties and sends them in this message):
          view = self.view
          view.custom.periodStart = payload["start"]
          view.custom.periodEnd = payload["end"]
          view.custom.exclusions = payload["exclusions"]
          view.custom.exclMessage = ""
          plant, lines = report.empty_summary()        # old results cleared until the next RUN
          view.custom.plant = plant
          view.custom.lines = lines
          view.custom.runStart = None                  # 2026-11-18: hides the downtime log until RUN
          view.custom.runEnd = None

## Section 5: Downtime log

    Downtime log (step 6; planned 2026-11-18, decisions: the log loads ON RUN and
    shows the period RUN used; before the first RUN the whole log is hidden, "no settings, no report";
    Reason and Responsible are multi-select Dropdowns):

      Report view, new custom properties (PERSISTENT, value null; 2026-11-19):
        runStart / runEnd   the period of the last successful RUN; null = nothing run yet
        (a non-persistent custom property with no binding is not saved with the view, so they
        vanished after saves / restarts; onStartup sets them back to None on every opening)

      BtnRun  onActionPerformed, two lines added after view.custom.lines = lines:
          view.custom.runStart = view.custom.periodStart
          view.custom.runEnd = view.custom.periodEnd

      EmbLog  Embedded View at the end of Report root (after LineCards); path DowntimeLog
          props.params: period_start bound to {view.custom.runStart}, period_end to {view.custom.runEnd}
          position.display:  !isNull({view.custom.runStart})       # hidden until the first RUN
          position.basis 750px (fixed: auto does not work, an Embedded View has no content height;
          the table scrolls inside for larger pages; 2026-11-19)

        Report root order: LoginBar, PeriodCard, ExclusionCard, PlantCard, LineCards, EmbLog

      DowntimeLog (embedded view, no page URL). Params (input, default null): period_start, period_end

        Custom:

          lineIds, reasonIds, personIds   PERSISTENT, value null (= All / no filter); persistent
                                          for the same reason as runStart / runEnd (2026-11-19)

          lineOptions   Query binding Lines/ListLines (polling off, Dataset) + Script transform:
                            return report.line_options(value)

          options       Expression Structure: start = {view.params.period_start},
                        end = {view.params.period_end}, lines = {view.custom.lineIds}
                        + Script transform:
                            return report.log_options(value["start"], value["end"], value["lines"])
                        Change script (keeps only the ticked items still offered):
                            self.custom.reasonIds = report.keep_offered(self.custom.reasonIds, self.custom.options.reasons)
                            self.custom.personIds = report.keep_offered(self.custom.personIds, self.custom.options.people)
                        (read through self, not currentValue: values nested in currentValue are still
                        QualifiedValues and cannot be looped over; fixed 2026-11-19)

          rows          Expression Structure: start, end (as above), lines = {view.custom.lineIds},
                        reasons = {view.custom.reasonIds}, people = {view.custom.personIds},
                        zone = {session.props.timeZoneId} + Script transform:
                            return report.log_rows(value["start"], value["end"], value["lines"],
                                                   value["reasons"], value["people"], value["zone"])

        Root: column, classes "Card Spaced"; LblLogTitle "DOWNTIME LOG", class CardTitle.

        LogFilters  Flex Container row, wrap, class Spaced; holds the three filter Dropdowns.

        DdLogLines  Dropdown, multiSelect true, showClearIcon true, grow 1, basis 200px,
                    placeholder "All lines"; options bound to {view.custom.lineOptions}; value
                    bidirectional to view.custom.lineIds (empty = all lines).

        DdLogReasons / DdLogPeople  Dropdown, multiSelect true; options bound to
                    {view.custom.options.reasons} / {view.custom.options.people}; value bidirectional to
                    view.custom.reasonIds / view.custom.personIds; placeholders "All reasons" / "All responsible"

        TblLog  Table, props.data bound to {view.custom.rows}; columns line, status,
                    downtime_started, response_started, reason, responsible, fixed_at, line_restarted,
                    duration (event_id is in each row for the issue form, step 7, not shown).
                    (2026-11-19: dates and duration are real values, not text, so header sorting is by
                    date / number, not alphabetical. The four date columns: render = date, dateFormat =
                    the default (MM/DD/YYYY HH:mm:ss). duration: render = number, numberFormat =
                    duration (00:00:00), value in seconds.)
                    Column widths (2026-12-01; strictWidth left unchanged): line 30, status 40,
                    downtime_started 155, response_started 155, reason 190, responsible 110,
                    fixed_at 155, line_restarted 155, duration 90 (replaces reason width 120).
                    props.pager.activeOption 10 (options 10, 25, 50, 100, 150).
                    Row classes: LogOpen background-color rgba(192,57,43,0.06),
                    LogNoIssue background-color rgba(230,160,0,0.10).
                    "No stops in this period." label shown when rows is empty.
