// Written by dev/t3-tools.py from T3 Code's source (MIT). Don't edit it by hand.

enum T3Tools {
  /// Name, what it does, is doing and did, to what, which kind it counts as, and its symbol.
  static let names = """
    link_pull_request|Link|Linking|Linked|a pull request|link-pr|pull-request
    link_pull_requests|Link|Linking|Linked|pull requests|link-pr|pull-request
    unlink_pull_request|Unlink|Unlinking|Unlinked|a pull request|unlink-pr|pull-request
    unlink_pull_requests|Unlink|Unlinking|Unlinked|pull requests by state|unlink-pr|pull-request
    list_thread_pull_requests|Check|Checking|Checked|linked pull requests|list-prs|pull-request
    watch_pull_request|Watch|Watching|Watching|a pull request|watch-pr|pull-request
    unwatch_pull_request|Stop watching|Unwatching|Stopped watching|a pull request|unwatch-pr|pull-request
    write_pull_request_guides|Write|Writing|Started writing|review guides|write-pr-guides|pull-request
    read_pull_request_guide|Read|Reading|Read|a review guide|read-pr-guide|pull-request
    list_issues|List|Listing|Listed|issues|list-issues|t3-code
    read_issue|Read|Reading|Read|an issue|read-issue|t3-code
    create_issue|File|Filing|Filed|an issue|create-issue|t3-code
    comment_on_issue|Comment on|Commenting on|Commented on|an issue|comment-issue|t3-code
    set_issue_state|Change|Changing|Changed|an issue's state|set-issue-state|t3-code
    link_issue|Link|Linking|Linked|an issue|link-issue|t3-code
    unlink_issue|Unlink|Unlinking|Unlinked|an issue|unlink-issue|t3-code
    list_thread_issues|Check|Checking|Checked|linked issues|list-thread-issues|t3-code
    pull_request_read|Read|Reading|Read|a pull request|read-pr|pull-request
    pull_request_list|List|Listing|Listed|pull requests|list-repo-prs|pull-request
    pull_request_create|Open|Opening|Opened|a pull request|create-pr|pull-request
    pull_request_update|Update|Updating|Updated|a pull request|update-pr|pull-request
    pull_request_respond|Respond|Responding|Responded|on a pull request|respond-pr|pull-request
    pull_request_review|Review|Reviewing|Reviewed|a pull request|review-pr|pull-request
    ci_logs|Read|Reading|Read|CI logs|ci-logs|pull-request
    ci_rerun|Re-run|Re-running|Re-ran|CI|ci-rerun|pull-request
    pull_request_merge|Merge|Merging|Merged|a pull request|merge-pr|pull-request
    orchestrator_capabilities|Get|Getting|Got|orchestration capabilities|capabilities|t3-code
    delegate_task|Delegate|Delegating|Delegated|a child task|delegate|t3-code
    task_status|Get|Getting|Got|delegated task status|task-status|t3-code
    task_cancel|Cancel|Canceling|Requested cancellation of|a delegated task|task-cancel|t3-code
    schedule_task|Schedule|Scheduling|Scheduled|a task|schedule-create|t3-code
    list_scheduled_tasks|List|Listing|Listed|scheduled tasks|schedule-list|t3-code
    update_scheduled_task|Update|Updating|Updated|a scheduled task|schedule-update|t3-code
    delete_scheduled_task|Delete|Deleting|Requested deletion of|a scheduled task|schedule-delete|t3-code
    request_secret|Ask for|Asking for|Asked for|a secret|secret-request|t3-code
    create_threads|Create|Creating|Created|T3 threads|thread-create|t3-code
    t3_thread_start|Start|Starting|Started|a T3 thread|thread-create|t3-code
    t3_thread_list|List|Listing|Listed|T3 threads|thread-list|t3-code
    t3_thread_read|Read|Reading|Read|a T3 thread|thread-read|t3-code
    t3_thread_send|Send|Sending|Sent|to a T3 thread|thread-send|t3-code
    t3_thread_wait|Wait|Waiting|Waited|for a T3 thread|thread-wait|t3-code
    t3_workflow_stop|Stop|Stopping|Requested a stop for|a workflow|workflow-stop|t3-code
    t3_background_wait|Update|Updating|Updated|background waits|background-wait|t3-code
    t3_thread_interrupt|Interrupt|Interrupting|Requested an interrupt of|a T3 thread|thread-interrupt|t3-code
    t3_thread_force_stop|Interrupt|Interrupting|Requested an interrupt of|a T3 thread|thread-interrupt|t3-code
    t3_worktree_handoff|Hand off|Handing off|Handed off|thread to a git worktree|worktree-handoff|t3-code
    t3_worktree_status|Get|Getting|Got|thread worktree status|worktree-status|t3-code
    preview_status|Get|Getting|Got|preview browser status|browser|browser
    preview_open|Open|Opening|Opened|a page in the preview browser|browser|browser
    preview_navigate|Navigate|Navigating|Navigated|the preview browser|browser|browser
    preview_dialog|Respond|Responding|Responded|to a preview browser dialog|browser|browser
    preview_snapshot|Take a snapshot of|Taking a snapshot of|Took a snapshot of|the preview page|browser|browser
    preview_act|Use|Using|Used|the preview browser|browser|browser
    preview_click|Click|Clicking|Clicked|in the preview browser|browser|browser
    preview_press|Press|Pressing|Pressed|a key in the preview browser|browser|browser
    preview_type|Type|Typing|Typed|in the preview browser|browser|browser
    preview_hover|Hover|Hovering|Hovered|in the preview browser|browser|browser
    preview_select|Choose|Choosing|Chose|an option in the preview browser|browser|browser
    preview_drag|Drag|Dragging|Dragged|in the preview browser|browser|browser
    preview_upload|Upload|Uploading|Uploaded|files to the preview browser|browser|browser
    preview_scroll|Scroll|Scrolling|Scrolled|the preview browser|browser|browser
    preview_resize|Resize|Resizing|Resized|the preview browser|browser|browser
    preview_evaluate|Evaluate|Evaluating|Evaluated|script in the preview browser|browser|browser
    preview_wait_for|Wait|Waiting|Waited|for the preview page|browser|browser
    preview_set_appearance|Set|Setting|Set|preview browser appearance|browser|browser
    preview_recording_start|Start|Starting|Started|recording the preview browser|browser|browser
    preview_recording_stop|Stop|Stopping|Stopped|recording the preview browser|browser|browser
    device_list|List|Listing|Listed|simulators and emulators|device|device
    device_open|Open|Opening|Opened|a device in the Device panel|device|device
    device_screenshot|Take a screenshot of|Taking a screenshot of|Took a screenshot of|the device|device|device
    device_close|Close|Closing|Closed|a device|device|device
    run_scheduled_task_now|Run|Running|Requested a run of|a scheduled task|schedule-run|t3-code
    t3_queue|Manage|Managing|Managed|queued messages|queue-edit|t3-code
    t3_pending_request|Handle|Handling|Handled|pending questions|question-respond|t3-code
    t3_workflow|Use|Using|Used|workflow runs|thread-send|t3-code
    t3_submit_output|Submit|Submitting|Submitted|the result|thread-send|t3-code
    t3_queue_list|List|Listing|Listed|queued messages|queue-list|t3-code
    t3_queue_read|Read|Reading|Read|a queued message|queue-read|t3-code
    t3_queue_edit|Edit|Editing|Edited|a queued message|queue-edit|t3-code
    t3_queue_cancel|Cancel|Canceling|Requested cancellation of|a queued run|queue-cancel|t3-code
    t3_queue_reorder|Reorder|Reordering|Reordered|a queued run|queue-reorder|t3-code
    t3_queue_promote_to_steer|Steer with|Steering with|Requested steering with|a queued message|queue-steer|t3-code
    t3_pending_request_list|List|Listing|Listed|pending questions|question-list|t3-code
    t3_pending_request_read|Read|Reading|Read|pending questions|question-read|t3-code
    t3_pending_request_respond|Answer|Answering|Answered|pending questions|question-respond|t3-code
    t3_thread_configuration|Read|Reading|Read|thread configuration|thread-configuration|t3-code
    t3_thread_configure|Use|Using|Used|thread model settings|thread-configure|t3-code
    t3_thread_transfer|Use|Using|Used|thread transfers|thread-fork|t3-code
    t3_thread_fork|Fork|Forking|Requested a fork of|this thread|thread-fork|t3-code
    t3_thread_merge_back|Merge|Merging|Requested a merge of|thread context|thread-merge|t3-code
    t3_thread_search|Search|Searching|Searched|thread content|thread-search|t3-code
    t3_thread_transfers|Read|Reading|Read|thread transfers|thread-transfers|t3-code
    t3_thread_organize|Organize|Organizing|Organized|a thread|thread-organize|t3-code
    t3_thread_group|Organize|Organizing|Organized|a thread|thread-organize|t3-code
    t3_thread_update|Update|Updating|Updated|T3 thread metadata|thread-update|t3-code
    t3_worktree_list|List|Listing|Listed|workspace branches|worktree-list|t3-code
    t3_preview_list|List|Listing|Listed|preview tabs|browser|browser
    t3_preview_close|Close|Closing|Closed|a preview tab|browser|browser
    t3_environment_read|Read|Reading|Read|environment preferences|environment-read|t3-code
    t3_thread_handoff|Ask|Asking|Asked|to move this thread to another environment|thread-update|t3-code
    t3_environment_links|List|Listing|Listed|linked environments|environment-links|t3-code
    t3_environment_link|Ask to link|Asking to link|Asked to link|an environment|environment-link|t3-code
    t3_environment_unlink|Forget|Forgetting|Forgot|a linked environment|environment-unlink|t3-code
    t3_environment_preferences_update|Update|Updating|Updated|environment preferences|environment-update|t3-code
    t3_theme_read|Read|Reading|Read|themes|theme-read|t3-code
    t3_theme_set|Set|Setting|Set|the theme|theme-set|t3-code
    t3_widget_set|Set|Setting|Set|a Home Screen widget|widget-set|t3-code
    t3_widget_list|List|Listing|Listed|Home Screen widgets|widget-list|t3-code
    t3_widget_delete|Delete|Deleting|Deleted|a Home Screen widget|widget-delete|t3-code
    t3_mcp_servers_read|List|Listing|Listed|MCP servers|mcp-server-list|t3-code
    t3_mcp_server_update|Set up|Setting up|Set up|an MCP server|mcp-server-update|t3-code
    t3_thread_launch|Launch|Launching|Launched|a project thread|thread-create|t3-code
    t3_thread_import|Import|Importing|Imported|a thread from another environment|thread-create|t3-code
    t3_project_list|List|Listing|Listed|projects|project-list|t3-code
    t3_project_read|Read|Reading|Read|a project|project-read|t3-code
    t3_project_create|Register|Registering|Registered|a project|project-create|t3-code
    t3_project_update|Update|Updating|Updated|a project|project-update|t3-code
    t3_project_delete|Delete|Deleting|Deleted|a project|project-delete|t3-code
    t3_project_clone|Clone|Cloning|Cloned|a repository|project-clone|t3-code
    t3_attachment_prepare_upload|Prepare|Preparing|Prepared|an attachment upload|attachment-prepare|t3-code
    t3_attachment_discard|Discard|Discarding|Discarded|a pending attachment|attachment-discard|t3-code
    t3_thread_send_attachments|Send|Sending|Sent|attachments|attachment-send|t3-code
    html_preview|Preview|Previewing|Previewed|an HTML page|html-preview|t3-code
    html_render|Render|Rendering|Rendered|an HTML page|html-render|t3-code
    send_to_user|Send|Sending|Sent|a message|send-to-user|t3-code
    t3_feedback|Write|Writing|Wrote|T3 feedback|feedback|t3-code
    tool_search|Search|Searching|Searched|T3 tools|tool-search|t3-code
    """

  /// A kind, and how so many of it are told: one, several, and the same when none of them worked.
  static let counts = """
    attachment-discard|Discarded # pending attachment|Discarded # pending attachments|Tried to discard # pending attachment|Tried to discard # pending attachments
    attachment-prepare|Prepared # attachment upload|Prepared # attachment uploads|Tried to prepare # attachment upload|Tried to prepare # attachment uploads
    attachment-send|Sent # attachment|Sent # attachments|Tried to send # attachment|Tried to send # attachments
    background-wait|Updated background waits # time|Updated background waits # times|Tried to update background waits # time|Tried to update background waits # times
    browser|Used browser # time|Used browser # times|Tried to use browser # time|Tried to use browser # times
    capabilities|Checked orchestration capabilities # time|Checked orchestration capabilities # times|Tried to check orchestration capabilities # time|Tried to check orchestration capabilities # times
    ci-logs|Read CI logs # time|Read CI logs # times|Tried to read CI logs # time|Tried to read CI logs # times
    ci-rerun|Re-ran CI # time|Re-ran CI # times|Tried to re-run CI # time|Tried to re-run CI # times
    comment-issue|Commented on # issue|Commented on # issues|Tried to comment on # issue|Tried to comment on # issues
    create-issue|Filed # issue|Filed # issues|Tried to file # issue|Tried to file # issues
    create-pr|Opened # pull request|Opened # pull requests|Tried to open # pull request|Tried to open # pull requests
    delegate|Delegated # task|Delegated # tasks|Tried to delegate # task|Tried to delegate # tasks
    device|Used device controls # time|Used device controls # times|Tried to use device controls # time|Tried to use device controls # times
    environment-link|Asked to link # environment|Asked to link # environments|Tried to ask to link # environment|Tried to ask to link # environments
    environment-links|Listed linked environments # time|Listed linked environments # times|Tried to list linked environments # time|Tried to list linked environments # times
    environment-read|Checked environment preferences # time|Checked environment preferences # times|Tried to check environment preferences # time|Tried to check environment preferences # times
    environment-unlink|Forgot # linked environment|Forgot # linked environments|Tried to forget # linked environment|Tried to forget # linked environments
    environment-update|Updated environment preferences # time|Updated environment preferences # times|Tried to update environment preferences # time|Tried to update environment preferences # times
    feedback|Wrote # T3 feedback report|Wrote # T3 feedback reports|Tried to write # T3 feedback report|Tried to write # T3 feedback reports
    html-preview|Previewed # HTML page|Previewed # HTML pages|Tried to preview # HTML page|Tried to preview # HTML pages
    html-render|Rendered # HTML page|Rendered # HTML pages|Tried to render # HTML page|Tried to render # HTML pages
    link-issue|Linked # issue|Linked # issues|Tried to link # issue|Tried to link # issues
    link-pr|Linked # pull request|Linked # pull requests|Tried to link # pull request|Tried to link # pull requests
    list-issues|Listed issues # time|Listed issues # times|Tried to list issues # time|Tried to list issues # times
    list-prs|Checked linked pull requests # time|Checked linked pull requests # times|Tried to check linked pull requests # time|Tried to check linked pull requests # times
    list-repo-prs|Listed pull requests # time|Listed pull requests # times|Tried to list pull requests # time|Tried to list pull requests # times
    list-thread-issues|Checked linked issues # time|Checked linked issues # times|Tried to check linked issues # time|Tried to check linked issues # times
    mcp-server-list|Checked MCP servers # time|Checked MCP servers # times|Tried to check MCP servers # time|Tried to check MCP servers # times
    mcp-server-update|Set up # MCP server|Set up # MCP servers|Tried to set up # MCP server|Tried to set up # MCP servers
    merge-pr|Merged # pull request|Merged # pull requests|Tried to merge # pull request|Tried to merge # pull requests
    project-clone|Cloned # repository|Cloned # repositories|Tried to clone # repository|Tried to clone # repositories
    project-create|Registered # project|Registered # projects|Tried to register # project|Tried to register # projects
    project-delete|Deleted # project|Deleted # projects|Tried to delete # project|Tried to delete # projects
    project-list|Listed projects # time|Listed projects # times|Tried to list projects # time|Tried to list projects # times
    project-read|Read # project|Read # projects|Tried to read # project|Tried to read # projects
    project-update|Updated # project|Updated # projects|Tried to update # project|Tried to update # projects
    question-list|Listed pending questions # time|Listed pending questions # times|Tried to list pending questions # time|Tried to list pending questions # times
    question-read|Read # pending question request|Read # pending question requests|Tried to read # pending question request|Tried to read # pending question requests
    question-respond|Answered # pending question request|Answered # pending question requests|Tried to answer # pending question request|Tried to answer # pending question requests
    queue-cancel|Requested cancellation of # queued run|Requested cancellation of # queued runs|Tried to cancel # queued run|Tried to cancel # queued runs
    queue-edit|Edited # queued message|Edited # queued messages|Tried to edit # queued message|Tried to edit # queued messages
    queue-list|Listed queued messages # time|Listed queued messages # times|Tried to list queued messages # time|Tried to list queued messages # times
    queue-read|Read # queued message|Read # queued messages|Tried to read # queued message|Tried to read # queued messages
    queue-reorder|Reordered # queued run|Reordered # queued runs|Tried to reorder # queued run|Tried to reorder # queued runs
    queue-steer|Requested steering with # queued message|Requested steering with # queued messages|Tried to steer with # queued message|Tried to steer with # queued messages
    read-issue|Read # issue|Read # issues|Tried to read # issue|Tried to read # issues
    read-pr|Read # pull request|Read # pull requests|Tried to read # pull request|Tried to read # pull requests
    read-pr-guide|Read # review guide|Read # review guides|Tried to read # review guide|Tried to read # review guides
    respond-pr|Responded on pull requests # time|Responded on pull requests # times|Tried to respond on pull requests # time|Tried to respond on pull requests # times
    review-pr|Reviewed # pull request|Reviewed # pull requests|Tried to review # pull request|Tried to review # pull requests
    schedule-create|Scheduled # task|Scheduled # tasks|Tried to schedule # task|Tried to schedule # tasks
    schedule-delete|Requested deletion of # scheduled task|Requested deletion of # scheduled tasks|Tried to delete # scheduled task|Tried to delete # scheduled tasks
    schedule-list|Listed scheduled tasks # time|Listed scheduled tasks # times|Tried to list scheduled tasks # time|Tried to list scheduled tasks # times
    schedule-run|Requested # scheduled task run|Requested # scheduled task runs|Tried to request # scheduled task run|Tried to request # scheduled task runs
    schedule-update|Updated # scheduled task|Updated # scheduled tasks|Tried to update # scheduled task|Tried to update # scheduled tasks
    secret-request|Asked for # secret|Asked for # secrets|Tried to ask for # secret|Tried to ask for # secrets
    send-to-user|Sent # message|Sent # messages|Tried to send # message|Tried to send # messages
    set-issue-state|Changed the state of # issue|Changed the state of # issues|Tried to change the state of # issue|Tried to change the state of # issues
    task-cancel|Requested cancellation of # task|Requested cancellation of # tasks|Tried to cancel # task|Tried to cancel # tasks
    task-status|Checked task status # time|Checked task status # times|Tried to check task status # time|Tried to check task status # times
    theme-read|Checked themes # time|Checked themes # times|Tried to check themes # time|Tried to check themes # times
    theme-set|Set the theme # time|Set the theme # times|Tried to set the theme # time|Tried to set the theme # times
    thread-configuration|Checked thread configuration # time|Checked thread configuration # times|Tried to check thread configuration # time|Tried to check thread configuration # times
    thread-configure|Set thread model # time|Set thread model # times|Tried to set thread model # time|Tried to set thread model # times
    thread-create|Created # thread|Created # threads|Requested thread creation # time|Requested thread creation # times
    thread-fork|Requested # thread fork|Requested # thread forks|Tried to request # thread fork|Tried to request # thread forks
    thread-interrupt|Requested interrupts for # thread|Requested interrupts for # threads|Tried to interrupt # thread|Tried to interrupt # threads
    thread-list|Listed threads # time|Listed threads # times|Tried to list threads # time|Tried to list threads # times
    thread-merge|Requested # context merge|Requested # context merges|Tried to request # context merge|Tried to request # context merges
    thread-organize|Organized threads # time|Organized threads # times|Tried to organize threads # time|Tried to organize threads # times
    thread-read|Read # thread|Read # threads|Tried to read # thread|Tried to read # threads
    thread-search|Searched threads # time|Searched threads # times|Tried to search threads # time|Tried to search threads # times
    thread-send|Sent # message|Sent # messages|Tried to send # message|Tried to send # messages
    thread-transfers|Checked thread transfers # time|Checked thread transfers # times|Tried to check thread transfers # time|Tried to check thread transfers # times
    thread-update|Updated # thread|Updated # threads|Tried to update # thread|Tried to update # threads
    thread-wait|Waited on # thread|Waited on # threads|Tried to wait on # thread|Tried to wait on # threads
    tool-search|Searched T3 tools # time|Searched T3 tools # times|Tried to search T3 tools # time|Tried to search T3 tools # times
    unlink-issue|Unlinked # issue|Unlinked # issues|Tried to unlink # issue|Tried to unlink # issues
    unlink-pr|Unlinked # pull request|Unlinked # pull requests|Tried to unlink # pull request|Tried to unlink # pull requests
    unwatch-pr|Stopped watching # pull request|Stopped watching # pull requests|Tried to stop watching # pull request|Tried to stop watching # pull requests
    update-pr|Updated # pull request|Updated # pull requests|Tried to update # pull request|Tried to update # pull requests
    watch-pr|Watching # pull request|Watching # pull requests|Tried to watch # pull request|Tried to watch # pull requests
    widget-delete|Deleted a Home Screen widget # time|Deleted Home Screen widgets # times|Tried to delete a Home Screen widget # time|Tried to delete Home Screen widgets # times
    widget-list|Listed Home Screen widgets # time|Listed Home Screen widgets # times|Tried to list Home Screen widgets # time|Tried to list Home Screen widgets # times
    widget-set|Set a Home Screen widget # time|Set Home Screen widgets # times|Tried to set a Home Screen widget # time|Tried to set Home Screen widgets # times
    workflow-stop|Requested stops for # workflow|Requested stops for # workflows|Tried to stop # workflow|Tried to stop # workflows
    worktree-handoff|Handed off to # worktree|Handed off to # worktrees|Tried to hand off to # worktree|Tried to hand off to # worktrees
    worktree-list|Listed workspace branches # time|Listed workspace branches # times|Tried to list workspace branches # time|Tried to list workspace branches # times
    worktree-status|Checked worktree status # time|Checked worktree status # times|Tried to check worktree status # time|Tried to check worktree status # times
    write-pr-guides|Started writing review guides # time|Started writing review guides # times|Tried to start writing review guides # time|Tried to start writing review guides # times
    """
}
