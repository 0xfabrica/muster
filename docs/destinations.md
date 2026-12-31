# What each tool does in each destination

A teammate works on this Mac or in a remote workspace (ADR 0075). `DestinationPolicy` decides, and
`theMatrixInTheDocsIsTheOneInForce` fails when a tool is missing here or the decision differs.

Every refusal in the third column is covered by `everyOtherToolIsRefusedEvenWhenCalledByName`, which
calls each tool the dispatcher knows by name, as if it had been offered, and counts zero uses of this Mac. The last
column names what else covers the row. All are in `Tests/MusterCoreTests/DestinationTests.swift`.

| Tool | On this Mac | In a remote workspace | Also covered by |
|---|---|---|---|
| `list_files` `find_files` `read_file` `search_files` `read_git` | Runs | Asks, then runs there | `aWorkspaceToolRunsThereAfterAYesAndNeverHere` |
| `write_file` `edit_file` | Runs, can be undone | Asks, then runs there | `aWorkspaceToolRunsThereAfterAYesAndNeverHere`, `restoreDoesNotReachBackToThisMac` |
| `run_command` | Asks, unless in full access | Asks, then runs there | `aWorkspaceToolRunsThereAfterAYesAndNeverHere`, `aBackgroundCommandIsRefusedThere` |
| `job_output` `job_kill` `job_list` | Runs | Refused: jobs live in this Mac's processes |  |
| `read_web` | Asks, unless trusted for the web | Refused: it would leave from this Mac |  |
| `read_output` | Runs | Refused: it reads files on this Mac | `longOutputIsNotKeptOnThisMac` |
| `connector_tool_details` `use_connector_tool` | As ADR 0009 says | Refused: connectors run from this Mac | `onlyWhatRunsThereIsOffered` |
| `daytona_computer` | Asks | Refused: a tool of its own, apart from destinations | `aRequestForACloudComputerDoesNotBuyOne` |
| `ask_teammate` `stop_handoff` | Runs | Refused: work does not pass between places | `workDoesNotPassBetweenItAndAnotherTeammate` |
| `post_in_room` | Runs | Refused: a post can give a local teammate the floor | `itDoesNotSpeakInARoom` |
| `calendar_events` `add_calendar_event` `list_reminders` `add_reminder` `find_contact` | As ADR 0017 says | Refused: apps on this Mac |  |
| `gmail_search` `gmail_read` `gmail_draft` `gcal_events` `gcal_add` `drive_search` `drive_read` `docs_read` `sheets_read` `sheets_append` | As ADR 0021 says | Refused: the person's accounts, from this Mac |  |
| `x_search_posts` `x_user_posts` `x_get_post` | Asks, unless trusted for the web | Refused: the person's account, from this Mac |  |
| `enter_computer_mode` `list_open_apps` `look_at_app` `capture_window` `point_at_control` `preview_action` `click_in_app` `type_in_app` `press_keys` `hand_over` | As ADR 0023 and 0058 say | Refused: this Mac's screen | `liveDriveAndTheScreenStayWithTheMac` |
| `open_app` `open_url` `drive_move` `drive_click` `drive_drag` `drive_scroll` `drive_type` `drive_key` `capture_screen_frame` `arm_trigger_action` `disarm_trigger_action` | Only in Full Live | Refused: this Mac's screen and input | `liveDriveAndTheScreenStayWithTheMac` |
| `list_logins` `ask_for_login` `fill_login` `list_cards` `fill_card` `list_addresses` `fill_address` | As ADR 0026, 0031 and 0035 say | Refused: the vault is on this Mac |  |
| `make_image` `voice_note` | As ADR 0073 and 0018 say | Refused: made and kept on this Mac |  |
| `show_document` | Runs | Refused: it saves a file on this Mac |  |
| `show_table` `show_chart` `ask_choices` `react` `update_plan` | Runs | Refused: not decided yet |  |
| `remember` `forget` `scratchpad_list` `scratchpad_add` `scratchpad_update` `scratchpad_remove` `search_history` `read_history` | Runs | Refused: shared with work on this Mac |  |
| `schedule_routine` `list_routines` `update_routine` `cancel_routine` `come_back_later` | Runs | Refused: not decided yet | `aRehearsedRoutineOffersNothingThere` |
| `use_skill` `read_skill_file` `tool_search` | Runs | Refused: skills and rare tools are for this Mac |  |
| `draft_email` `draft_message` `request_ship_pr` | Shows a card | Refused: sent from this Mac |  |

A connector's own tools (`<app>__<tool>`) are refused in a remote workspace like `use_connector_tool`.

## On Muster Server

Every teammate there works in a workspace beside the server, so the third column is what holds. What differs, reads that its owner
lets go without a card and jobs, is in [muster-server.md](muster-server.md#what-a-teammate-can-do-there) (ADR 0078).

## When nothing runs at all

| The teammate's destination | What happens | Covered by |
|---|---|---|
| Saved before destinations existed | This Mac, with nothing else changed | `aFileFromBeforeDestinationsOpensOnThisMacWithNothingElseChanged` |
| A value Muster cannot read | Blocked, and the value is kept | `aDestinationNobodyCanReadIsNeverThisMac`, `aBrokenDestinationStopsBeforeTheBrainAndLeavesTheOthersWorking` |
| A workspace that was removed or moved | Blocked until the person chooses again | `aStaleOrMissingWorkspaceAnswersNothing` |
| A workspace that is not connected | The step fails, with no card | `withoutAConnectionNothingIsAskedOrRun` |
| Connection lost while a card waits, or during the step | The step fails, once, and is not tried here | `aConnectionLostWhileTheCardWaitsRunsNothing`, `aFailureThereIsNotTriedHere` |
| Changed while a card waits | The card is denied and a late yes does nothing | `aWaitingCardDoesNotSurviveAChange`, `aCommandWaitingHereDoesNotRunThere` |
| A quit between a remote card and its yes | The card says it did not run, wherever the teammate works by then | `aYesDoesNotOutliveAQuitThere`, `aCardThatWaitedThroughAQuitHasToBeAskedAgain` |
| Same Mac, another folder between a quit and the yes | The card says it did not run | `auditRestartProject`, `aYesAfterARelaunchIsForTheProjectItWasAskedIn` |

How a step in a remote workspace is shown, approved, taken once and recovered is ADR 0077, and its tests are in
`Tests/MusterCoreTests/RemoteWorkflowTests.swift`.
