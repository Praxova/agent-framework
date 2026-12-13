using System.Text.Json;
using Praxova.Admin.Core.Entities;
using Praxova.Admin.Core.Enums;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;

namespace Praxova.Admin.Infrastructure.Data.Seeding;

/// <summary>
/// Seeds built-in workflow definitions.
/// </summary>
public class WorkflowSeeder
{
    private readonly PraxovaDbContext _context;
    private readonly ILogger<WorkflowSeeder> _logger;

    public WorkflowSeeder(PraxovaDbContext context, ILogger<WorkflowSeeder> logger)
    {
        _context = context;
        _logger = logger;
    }

    public async Task SeedAsync()
    {
        await SeedPasswordResetWorkflow();
        await SeedHelpdeskPasswordResetWorkflow();

        // Sub-workflows (no Trigger/Classify — used by dispatcher)
        var pwResetSub = await SeedPasswordResetSubWorkflow();
        var groupMembershipSub = await SeedGroupMembershipSubWorkflow();
        var filePermissionsSub = await SeedFilePermissionsSubWorkflow();
        var softwareInstallSub = await SeedSoftwareInstallSubWorkflow();

        // Dispatcher workflow (routes to sub-workflows)
        if (pwResetSub != null && groupMembershipSub != null && filePermissionsSub != null)
        {
            await SeedDispatcherWorkflow(pwResetSub, groupMembershipSub, filePermissionsSub, softwareInstallSub);
        }

        await FixTransitionOutputIndexes();
        await CreateCustomerCopiesAsync();
        await UpgradeLegacySubWorkflowsAsync();
        await _context.SaveChangesAsync();
    }

    /// <summary>
    /// Fixes OutputIndex on branching transitions that should use output_2 (index 1).
    /// This is a one-time migration for existing data.
    /// </summary>
    private async Task FixTransitionOutputIndexes()
    {
        // Fix branching transitions that should use output_2 (OutputIndex = 1)
        var branchingTransitions = await _context.StepTransitions
            .Include(t => t.FromStep)
            .Where(t => t.OutputIndex == 0 && t.FromStep != null && (
                // Classify → Escalate (low confidence)
                (t.FromStep.StepType == StepType.Classify && t.Condition != null && t.Condition.Contains("< 0.8")) ||
                // Validate → Escalate (invalid)
                (t.FromStep.StepType == StepType.Validate && t.Condition != null && t.Condition.Contains("false")) ||
                // Execute → Escalate (failure)
                (t.FromStep.StepType == StepType.Execute && t.Condition != null && t.Condition.Contains("false"))
            ))
            .ToListAsync();

        if (branchingTransitions.Any())
        {
            foreach (var t in branchingTransitions)
            {
                t.OutputIndex = 1;
                _logger.LogInformation("Fixed OutputIndex for transition: {From} -> (condition: {Cond})",
                    t.FromStep?.Name, t.Condition);
            }
            await _context.SaveChangesAsync();
        }
    }

    private async Task SeedPasswordResetWorkflow()
    {
        const string workflowName = "password-reset-standard";

        var existing = await _context.WorkflowDefinitions
            .Include(w => w.Steps)
            .ThenInclude(s => s.OutgoingTransitions)
            .FirstOrDefaultAsync(w => w.Name == workflowName);

        if (existing == null)
        {
            // Get the password-reset-examples example set to link to this workflow
            var exampleSet = await _context.ExampleSets
                .FirstOrDefaultAsync(e => e.Name == "password-reset-examples");

            var workflow = new WorkflowDefinition
            {
                Name = workflowName,
                DisplayName = "Password Reset - Standard Flow",
                Description = "Automated password reset workflow with LLM classification and validation",
                Version = "1.0.0",
                ExampleSetId = exampleSet?.Id,
                IsBuiltIn = true,
                IsActive = true
            };

            // Create steps with visual layout positions
            var triggerStep = new WorkflowStep
            {
                Name = "trigger",
                DisplayName = "Ticket Received",
                StepType = StepType.Trigger,
                ConfigurationJson = """{"criteria": {"category": "Account Access", "subcategory": "Password Reset"}}""",
                PositionX = 100,
                PositionY = 200,
                DrawflowNodeId = 1,
                SortOrder = 0,
                WorkflowDefinition = workflow
            };

            var classifyStep = new WorkflowStep
            {
                Name = "classify",
                DisplayName = "Classify & Extract",
                StepType = StepType.Classify,
                ConfigurationJson = """{"use_example_set": "password-reset-examples", "model": "claude-sonnet-4-5", "temperature": 0.0, "extract_fields": ["affected_user", "caller_name", "confidence", "should_escalate", "escalation_reason"]}""",
                PositionX = 300,
                PositionY = 200,
                DrawflowNodeId = 2,
                SortOrder = 1,
                WorkflowDefinition = workflow
            };

            var validateStep = new WorkflowStep
            {
                Name = "validate",
                DisplayName = "Validate Confidence",
                StepType = StepType.Validate,
                ConfigurationJson = """{"rules": [{"field": "confidence", "operator": ">=", "value": 0.75}]}""",
                PositionX = 500,
                PositionY = 200,
                DrawflowNodeId = 3,
                SortOrder = 2,
                WorkflowDefinition = workflow
            };

            var escalateStep = new WorkflowStep
            {
                Name = "escalate",
                DisplayName = "Escalate to Human",
                StepType = StepType.Escalate,
                ConfigurationJson = """{"assignment_group": "IT-Tier2", "reason_field": "escalation_reason"}""",
                PositionX = 500,
                PositionY = 350,
                DrawflowNodeId = 4,
                SortOrder = 3,
                WorkflowDefinition = workflow
            };

            var executeStep = new WorkflowStep
            {
                Name = "execute",
                DisplayName = "Reset Password",
                StepType = StepType.Execute,
                ConfigurationJson = """{"tool": "ad_reset_password", "parameters": {"username": "{{affected_user}}", "notify": true}}""",
                PositionX = 700,
                PositionY = 200,
                DrawflowNodeId = 5,
                SortOrder = 4,
                WorkflowDefinition = workflow
            };

            var notifyStep = new WorkflowStep
            {
                Name = "notify",
                DisplayName = "Send Notification",
                StepType = StepType.Notify,
                ConfigurationJson = """{"template": "password_reset_success", "recipient_field": "caller_name", "include_temp_password": true}""",
                PositionX = 900,
                PositionY = 200,
                DrawflowNodeId = 6,
                SortOrder = 5,
                WorkflowDefinition = workflow
            };

            var endSuccessStep = new WorkflowStep
            {
                Name = "end-success",
                DisplayName = "Completed Successfully",
                StepType = StepType.End,
                ConfigurationJson = """{"status": "resolved", "resolution_code": "Automated - Password Reset"}""",
                PositionX = 1100,
                PositionY = 200,
                DrawflowNodeId = 7,
                SortOrder = 6,
                WorkflowDefinition = workflow
            };

            var endEscalatedStep = new WorkflowStep
            {
                Name = "end-escalated",
                DisplayName = "Escalated for Review",
                StepType = StepType.End,
                ConfigurationJson = """{"status": "pending", "resolution_code": "Escalated - Requires Review"}""",
                PositionX = 700,
                PositionY = 350,
                DrawflowNodeId = 8,
                SortOrder = 7,
                WorkflowDefinition = workflow
            };

            workflow.Steps.Add(triggerStep);
            workflow.Steps.Add(classifyStep);
            workflow.Steps.Add(validateStep);
            workflow.Steps.Add(escalateStep);
            workflow.Steps.Add(executeStep);
            workflow.Steps.Add(notifyStep);
            workflow.Steps.Add(endSuccessStep);
            workflow.Steps.Add(endEscalatedStep);

            _context.WorkflowDefinitions.Add(workflow);
            await _context.SaveChangesAsync();

            // Create transitions after steps have IDs
            var transitions = new List<StepTransition>
            {
                // Main flow
                new StepTransition
                {
                    FromStepId = triggerStep.Id,
                    ToStepId = classifyStep.Id,
                    Label = "Ticket Received",
                    OutputIndex = 0,
                    InputIndex = 0
                },
                new StepTransition
                {
                    FromStepId = classifyStep.Id,
                    ToStepId = validateStep.Id,
                    Label = "Classified",
                    OutputIndex = 0,
                    InputIndex = 0
                },
                // High confidence path
                new StepTransition
                {
                    FromStepId = validateStep.Id,
                    ToStepId = executeStep.Id,
                    Label = "Valid (≥75%)",
                    Condition = "confidence >= 0.75",
                    OutputIndex = 0,
                    InputIndex = 0
                },
                new StepTransition
                {
                    FromStepId = executeStep.Id,
                    ToStepId = notifyStep.Id,
                    Label = "Success",
                    OutputIndex = 0,
                    InputIndex = 0
                },
                new StepTransition
                {
                    FromStepId = notifyStep.Id,
                    ToStepId = endSuccessStep.Id,
                    Label = "Notified",
                    OutputIndex = 0,
                    InputIndex = 0
                },
                // Low confidence path (escalation)
                new StepTransition
                {
                    FromStepId = validateStep.Id,
                    ToStepId = escalateStep.Id,
                    Label = "Invalid (<75%)",
                    Condition = "confidence < 0.75",
                    OutputIndex = 1,
                    InputIndex = 0
                },
                new StepTransition
                {
                    FromStepId = escalateStep.Id,
                    ToStepId = endEscalatedStep.Id,
                    Label = "Escalated",
                    OutputIndex = 0,
                    InputIndex = 0
                },
                // Error handling - execute failure also escalates
                new StepTransition
                {
                    FromStepId = executeStep.Id,
                    ToStepId = escalateStep.Id,
                    Label = "Failed",
                    Condition = "execution_status == 'failed'",
                    OutputIndex = 1,
                    InputIndex = 0
                },
                new StepTransition
                {
                    FromStepId = classifyStep.Id,
                    ToStepId = escalateStep.Id,
                    Label = "Should Escalate",
                    Condition = "should_escalate == true",
                    OutputIndex = 1,
                    InputIndex = 0
                }
            };

            _context.StepTransitions.AddRange(transitions);
            await _context.SaveChangesAsync();

            _logger.LogInformation("Seeded built-in workflow: {WorkflowName} with {StepCount} steps and {TransitionCount} transitions",
                workflowName, workflow.Steps.Count, transitions.Count);
        }
        else
        {
            _logger.LogDebug("Built-in workflow already exists: {WorkflowName}", workflowName);
        }
    }

    private async Task SeedHelpdeskPasswordResetWorkflow()
    {
        const string workflowName = "helpdesk-password-reset-workflow";

        var existing = await _context.WorkflowDefinitions
            .Include(w => w.Steps)
            .ThenInclude(s => s.OutgoingTransitions)
            .FirstOrDefaultAsync(w => w.Name == workflowName);

        if (existing != null)
        {
            _logger.LogDebug("Built-in workflow already exists: {WorkflowName}", workflowName);
            return;
        }

        _logger.LogInformation("Seeding workflow: {WorkflowName}", workflowName);

        // Ensure helpdesk-01 exists
        var agent = await EnsureTestAgentExistsAsync();

        // Get required rulesets
        var securityDefaults = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "security-defaults");
        var classificationRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "classification-rules");
        var securityRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "security-rules");
        var communicationRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "communication-rules");
        var auditRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "audit-rules");

        if (securityDefaults == null || classificationRules == null || securityRules == null ||
            communicationRules == null || auditRules == null)
        {
            _logger.LogWarning("Required rulesets not found. Skipping workflow seed.");
            return;
        }

        // Get example set
        var passwordResetExamples = await _context.ExampleSets
            .FirstOrDefaultAsync(e => e.Name == "password-reset-examples");

        // Create workflow
        var workflow = new WorkflowDefinition
        {
            Name = workflowName,
            DisplayName = "Helpdesk Password Reset Workflow",
            Description = "Automated workflow for handling password reset requests from ServiceNow",
            Version = "1.0.0",
            TriggerType = "ServiceNow",
            TriggerConfigJson = """{"pollIntervalSeconds": 30, "assignmentGroup": "Helpdesk"}""",
            ExampleSetId = passwordResetExamples?.Id,
            IsActive = true,
            IsBuiltIn = true
        };

        _context.WorkflowDefinitions.Add(workflow);
        await _context.SaveChangesAsync();

        // Create steps
        var triggerStep = new WorkflowStep
        {
            Name = "trigger-start",
            StepType = StepType.Trigger,
            ConfigurationJson = """{"source": "servicenow"}""",
            PositionX = 100,
            PositionY = 300,
            SortOrder = 1,
            WorkflowDefinitionId = workflow.Id
        };

        var classifyStep = new WorkflowStep
        {
            Name = "classify-ticket",
            StepType = StepType.Classify,
            ConfigurationJson = """{"use_example_set": "password-reset-examples"}""",
            PositionX = 300,
            PositionY = 300,
            SortOrder = 2,
            WorkflowDefinitionId = workflow.Id
        };

        var validateStep = new WorkflowStep
        {
            Name = "validate-request",
            StepType = StepType.Validate,
            ConfigurationJson = """{"checks": ["user_exists", "not_admin", "requester_authorized"]}""",
            PositionX = 500,
            PositionY = 200,
            SortOrder = 3,
            WorkflowDefinitionId = workflow.Id
        };

        var executeStep = new WorkflowStep
        {
            Name = "execute-reset",
            StepType = StepType.Execute,
            ConfigurationJson = """{"capability": "ad-password-reset", "param_mapping": {"username": "affected_user", "ticket_number": "ticket_id"}}""",
            PositionX = 700,
            PositionY = 200,
            SortOrder = 4,
            WorkflowDefinitionId = workflow.Id
        };

        var notifyStep = new WorkflowStep
        {
            Name = "notify-user",
            StepType = StepType.Notify,
            ConfigurationJson = """{"template": "password-reset-success", "channel": "ticket-comment", "includeTempPassword": true}""",
            PositionX = 900,
            PositionY = 200,
            SortOrder = 5,
            WorkflowDefinitionId = workflow.Id
        };

        var escalateStep = new WorkflowStep
        {
            Name = "escalate-to-human",
            StepType = StepType.Escalate,
            ConfigurationJson = """{"targetGroup": "Level 2 Support", "preserveWorkNotes": true}""",
            PositionX = 500,
            PositionY = 450,
            SortOrder = 6,
            WorkflowDefinitionId = workflow.Id
        };

        var closeStep = new WorkflowStep
        {
            Name = "close-ticket",
            StepType = StepType.UpdateTicket,
            ConfigurationJson = """{"state": "resolved", "closeCode": "automated", "addResolutionNotes": true}""",
            PositionX = 900,
            PositionY = 400,
            SortOrder = 7,
            WorkflowDefinitionId = workflow.Id
        };

        _context.WorkflowSteps.AddRange(new[] { triggerStep, classifyStep, validateStep, executeStep, notifyStep, escalateStep, closeStep });
        await _context.SaveChangesAsync();

        // Create transitions
        var transitions = new List<StepTransition>
        {
            // trigger-start → classify-ticket
            new() { FromStepId = triggerStep.Id, ToStepId = classifyStep.Id, Label = "start", OutputIndex = 0, SortOrder = 1 },

            // classify-ticket → validate-request (high confidence) - output_1
            new() { FromStepId = classifyStep.Id, ToStepId = validateStep.Id, Condition = "confidence >= 0.8", Label = "high-confidence", OutputIndex = 0, SortOrder = 1 },

            // classify-ticket → escalate-to-human (low confidence) - output_2
            new() { FromStepId = classifyStep.Id, ToStepId = escalateStep.Id, Condition = "confidence < 0.8", Label = "low-confidence", OutputIndex = 1, SortOrder = 2 },

            // validate-request → execute-reset (valid) - output_1
            new() { FromStepId = validateStep.Id, ToStepId = executeStep.Id, Condition = "valid == true", Label = "valid", OutputIndex = 0, SortOrder = 1 },

            // validate-request → escalate-to-human (invalid) - output_2
            new() { FromStepId = validateStep.Id, ToStepId = escalateStep.Id, Condition = "valid == false", Label = "invalid", OutputIndex = 1, SortOrder = 2 },

            // execute-reset → notify-user (success) - output_1
            new() { FromStepId = executeStep.Id, ToStepId = notifyStep.Id, Condition = "success == true", Label = "success", OutputIndex = 0, SortOrder = 1 },

            // execute-reset → escalate-to-human (failure) - output_2
            new() { FromStepId = executeStep.Id, ToStepId = escalateStep.Id, Condition = "success == false", Label = "failure", OutputIndex = 1, SortOrder = 2 },

            // notify-user → close-ticket
            new() { FromStepId = notifyStep.Id, ToStepId = closeStep.Id, Label = "done", OutputIndex = 0, SortOrder = 1 },

            // escalate-to-human → close-ticket
            new() { FromStepId = escalateStep.Id, ToStepId = closeStep.Id, Label = "escalated", OutputIndex = 0, SortOrder = 1 }
        };

        _context.StepTransitions.AddRange(transitions);
        await _context.SaveChangesAsync();

        // Create workflow-level ruleset mappings
        var workflowRulesetMappings = new List<WorkflowRulesetMapping>
        {
            new() { WorkflowDefinitionId = workflow.Id, RulesetId = securityDefaults.Id, Priority = 100, IsEnabled = true },
            new() { WorkflowDefinitionId = workflow.Id, RulesetId = auditRules.Id, Priority = 200, IsEnabled = true }
        };
        _context.WorkflowRulesetMappings.AddRange(workflowRulesetMappings);

        // Create step-level ruleset mappings
        var stepRulesetMappings = new List<StepRulesetMapping>
        {
            new() { WorkflowStepId = classifyStep.Id, RulesetId = classificationRules.Id, Priority = 100, IsEnabled = true },
            new() { WorkflowStepId = validateStep.Id, RulesetId = securityRules.Id, Priority = 100, IsEnabled = true },
            new() { WorkflowStepId = executeStep.Id, RulesetId = securityRules.Id, Priority = 100, IsEnabled = true },
            new() { WorkflowStepId = notifyStep.Id, RulesetId = communicationRules.Id, Priority = 100, IsEnabled = true }
        };
        _context.StepRulesetMappings.AddRange(stepRulesetMappings);
        await _context.SaveChangesAsync();

        // Link workflow to helpdesk-01
        agent.WorkflowDefinitionId = workflow.Id;
        agent.UpdatedAt = DateTime.UtcNow;
        await _context.SaveChangesAsync();

        _logger.LogInformation("Successfully seeded workflow '{WorkflowName}' with {StepCount} steps and linked to agent '{AgentName}'",
            workflowName, 7, agent.Name);
    }

    private async Task SeedDispatcherWorkflow(
        WorkflowDefinition pwResetSub,
        WorkflowDefinition groupMembershipSub,
        WorkflowDefinition filePermissionsSub,
        WorkflowDefinition? softwareInstallSub)
    {
        const string name = "it-dispatch";

        var existing = await _context.WorkflowDefinitions
            .FirstOrDefaultAsync(w => w.Name == name);
        if (existing != null) return;

        var classificationRules = await _context.Rulesets
            .FirstOrDefaultAsync(r => r.Name == "classification-rules");
        var securityDefaults = await _context.Rulesets
            .FirstOrDefaultAsync(r => r.Name == "security-defaults");

        // Get example set for classification
        var exampleSet = await _context.ExampleSets
            .FirstOrDefaultAsync(e => e.Name == "it-dispatch-classification");

        var workflow = new WorkflowDefinition
        {
            Name = name,
            DisplayName = "IT Helpdesk Dispatcher",
            Description = "Central dispatcher that classifies incoming tickets and routes to specialized sub-workflows. Single classification pass, dynamic routing.",
            Version = "1.0.0",
            TriggerType = "ServiceNow",
            TriggerConfigJson = """{"pollIntervalSeconds": 30}""",
            ExampleSetId = exampleSet?.Id,
            IsActive = true,
            IsBuiltIn = true
        };

        _context.WorkflowDefinitions.Add(workflow);
        await _context.SaveChangesAsync();

        // === Steps ===

        var trigger = new WorkflowStep
        {
            Name = "trigger",
            DisplayName = "Ticket Received",
            StepType = StepType.Trigger,
            ConfigurationJson = """{"source": "servicenow"}""",
            PositionX = 100,
            PositionY = 300,
            SortOrder = 1,
            WorkflowDefinitionId = workflow.Id
        };

        var classify = new WorkflowStep
        {
            Name = "classify",
            DisplayName = "Classify Ticket",
            StepType = StepType.Classify,
            ConfigurationJson = """{"use_example_set": "it-dispatch-classification", "extract_fields": ["ticket_type", "affected_user", "caller_name", "confidence", "should_escalate", "escalation_reason"]}""",
            PositionX = 350,
            PositionY = 300,
            SortOrder = 2,
            WorkflowDefinitionId = workflow.Id
        };

        var approveClassification = new WorkflowStep
        {
            Name = "approve-classification",
            DisplayName = "Approve Classification",
            StepType = StepType.Approval,
            ConfigurationJson = """{"description_template": "Classified as {{ticket_type}} (confidence: {{confidence}}). Affected user: {{affected_user}}. Proposed action: route to {{ticket_type}} sub-workflow.", "auto_approve_threshold": 0.99, "timeout_minutes": 60, "timeout_action": "escalate", "context_fields_to_display": ["ticket_type", "confidence", "affected_user", "reasoning"]}""",
            PositionX = 550,
            PositionY = 300,
            SortOrder = 3,
            WorkflowDefinitionId = workflow.Id
        };

        // SubWorkflow steps — each references a sub-workflow by name and ID
        var subPwReset = new WorkflowStep
        {
            Name = "sub-password-reset",
            DisplayName = "Password Reset",
            StepType = StepType.SubWorkflow,
            ConfigurationJson = System.Text.Json.JsonSerializer.Serialize(new
            {
                workflow_id = pwResetSub.Id.ToString(),
                workflow_name = pwResetSub.Name
            }),
            PositionX = 800,
            PositionY = 150,
            SortOrder = 4,
            WorkflowDefinitionId = workflow.Id
        };

        var subGroupMembership = new WorkflowStep
        {
            Name = "sub-group-membership",
            DisplayName = "Group Membership",
            StepType = StepType.SubWorkflow,
            ConfigurationJson = System.Text.Json.JsonSerializer.Serialize(new
            {
                workflow_id = groupMembershipSub.Id.ToString(),
                workflow_name = groupMembershipSub.Name
            }),
            PositionX = 800,
            PositionY = 300,
            SortOrder = 5,
            WorkflowDefinitionId = workflow.Id
        };

        var subFilePermissions = new WorkflowStep
        {
            Name = "sub-file-permissions",
            DisplayName = "File Permissions",
            StepType = StepType.SubWorkflow,
            ConfigurationJson = System.Text.Json.JsonSerializer.Serialize(new
            {
                workflow_id = filePermissionsSub.Id.ToString(),
                workflow_name = filePermissionsSub.Name
            }),
            PositionX = 800,
            PositionY = 450,
            SortOrder = 6,
            WorkflowDefinitionId = workflow.Id
        };

        WorkflowStep? subSoftwareInstall = null;
        if (softwareInstallSub != null)
        {
            subSoftwareInstall = new WorkflowStep
            {
                Name = "sub-software-install",
                DisplayName = "Software Install",
                StepType = StepType.SubWorkflow,
                ConfigurationJson = System.Text.Json.JsonSerializer.Serialize(new
                {
                    workflow_id = softwareInstallSub.Id.ToString(),
                    workflow_name = softwareInstallSub.Name
                }),
                PositionX = 800,
                PositionY = 600,
                SortOrder = 7,
                WorkflowDefinitionId = workflow.Id
            };
        }

        var escalate = new WorkflowStep
        {
            Name = "escalate-unknown",
            DisplayName = "Escalate Unknown",
            StepType = StepType.Escalate,
            ConfigurationJson = """{"targetGroup": "Level 2 Support", "reason": "Unrecognized ticket type"}""",
            PositionX = 800,
            PositionY = 750,
            SortOrder = 8,
            WorkflowDefinitionId = workflow.Id
        };

        var endSuccess = new WorkflowStep
        {
            Name = "end-success",
            DisplayName = "Resolved",
            StepType = StepType.End,
            ConfigurationJson = """{"status": "resolved"}""",
            PositionX = 1100,
            PositionY = 300,
            SortOrder = 9,
            WorkflowDefinitionId = workflow.Id
        };

        var endEscalated = new WorkflowStep
        {
            Name = "end-escalated",
            DisplayName = "Escalated",
            StepType = StepType.End,
            ConfigurationJson = """{"status": "pending"}""",
            PositionX = 1100,
            PositionY = 750,
            SortOrder = 10,
            WorkflowDefinitionId = workflow.Id
        };

        var stepsToAdd = new List<WorkflowStep>
        {
            trigger, classify, approveClassification,
            subPwReset, subGroupMembership, subFilePermissions,
            escalate, endSuccess, endEscalated
        };
        if (subSoftwareInstall != null)
            stepsToAdd.Insert(6, subSoftwareInstall); // before escalate

        _context.WorkflowSteps.AddRange(stepsToAdd);
        await _context.SaveChangesAsync();

        // === Transitions ===
        var transitions = new List<StepTransition>
        {
            // Trigger → Classify
            new() { FromStepId = trigger.Id, ToStepId = classify.Id,
                    Label = "start", OutputIndex = 0 },

            // Classify → Approval (high confidence)
            new() { FromStepId = classify.Id, ToStepId = approveClassification.Id,
                    Condition = "confidence >= 0.7",
                    Label = "high-confidence", OutputIndex = 0 },

            // Classify → Escalate (unknown type or low confidence)
            new() { FromStepId = classify.Id, ToStepId = escalate.Id,
                    Condition = "ticket_type == 'unknown' or confidence < 0.7",
                    Label = "unknown", OutputIndex = 1 },

            // Approval → SubWorkflows (approved, routed by ticket_type)
            new() { FromStepId = approveClassification.Id, ToStepId = subPwReset.Id,
                    Condition = "outcome == 'approved' and ticket_type == 'password-reset'",
                    Label = "password-reset", OutputIndex = 0 },

            new() { FromStepId = approveClassification.Id, ToStepId = subGroupMembership.Id,
                    Condition = "outcome == 'approved' and ticket_type == 'group-membership'",
                    Label = "group-membership", OutputIndex = 0 },

            new() { FromStepId = approveClassification.Id, ToStepId = subFilePermissions.Id,
                    Condition = "outcome == 'approved' and ticket_type == 'file-permissions'",
                    Label = "file-permissions", OutputIndex = 0 },

            // Approval → Escalate (rejected)
            new() { FromStepId = approveClassification.Id, ToStepId = escalate.Id,
                    Condition = "outcome == 'rejected'",
                    Label = "rejected", OutputIndex = 1 },

            // SubWorkflow completed → End-Success
            new() { FromStepId = subPwReset.Id, ToStepId = endSuccess.Id,
                    Condition = "outcome == 'completed'",
                    Label = "completed", OutputIndex = 0 },
            new() { FromStepId = subGroupMembership.Id, ToStepId = endSuccess.Id,
                    Condition = "outcome == 'completed'",
                    Label = "completed", OutputIndex = 0 },
            new() { FromStepId = subFilePermissions.Id, ToStepId = endSuccess.Id,
                    Condition = "outcome == 'completed'",
                    Label = "completed", OutputIndex = 0 },

            // SubWorkflow escalated → End-Escalated
            new() { FromStepId = subPwReset.Id, ToStepId = endEscalated.Id,
                    Condition = "outcome == 'escalated'",
                    Label = "escalated", OutputIndex = 1 },
            new() { FromStepId = subGroupMembership.Id, ToStepId = endEscalated.Id,
                    Condition = "outcome == 'escalated'",
                    Label = "escalated", OutputIndex = 1 },
            new() { FromStepId = subFilePermissions.Id, ToStepId = endEscalated.Id,
                    Condition = "outcome == 'escalated'",
                    Label = "escalated", OutputIndex = 1 },

            // Escalate → End-Escalated
            new() { FromStepId = escalate.Id, ToStepId = endEscalated.Id,
                    Label = "escalated", OutputIndex = 0 },
        };

        // Add software install routing if sub-workflow exists
        if (subSoftwareInstall != null)
        {
            transitions.Add(new StepTransition
            {
                FromStepId = approveClassification.Id,
                ToStepId = subSoftwareInstall.Id,
                Condition = "outcome == 'approved' and ticket_type == 'software-install'",
                Label = "software-install",
                OutputIndex = 0
            });
            transitions.Add(new StepTransition
            {
                FromStepId = subSoftwareInstall.Id,
                ToStepId = endSuccess.Id,
                Condition = "outcome == 'completed'",
                Label = "completed",
                OutputIndex = 0
            });
            transitions.Add(new StepTransition
            {
                FromStepId = subSoftwareInstall.Id,
                ToStepId = endEscalated.Id,
                Condition = "outcome == 'escalated'",
                Label = "escalated",
                OutputIndex = 1
            });
        }

        _context.StepTransitions.AddRange(transitions);

        // Workflow-level rulesets
        if (securityDefaults != null)
        {
            _context.WorkflowRulesetMappings.Add(new WorkflowRulesetMapping
            {
                WorkflowDefinitionId = workflow.Id,
                RulesetId = securityDefaults.Id,
                Priority = 100,
                IsEnabled = true
            });
        }
        // Step-level rulesets
        if (classificationRules != null)
        {
            _context.StepRulesetMappings.Add(new StepRulesetMapping
            {
                WorkflowStepId = classify.Id,
                RulesetId = classificationRules.Id,
                Priority = 100,
                IsEnabled = true
            });
        }

        await _context.SaveChangesAsync();

        // Link dispatcher to helpdesk-01
        var agent = await _context.Agents.FirstOrDefaultAsync(a => a.Name == "helpdesk-01");
        if (agent != null)
        {
            agent.WorkflowDefinitionId = workflow.Id;
            agent.UpdatedAt = DateTime.UtcNow;
            await _context.SaveChangesAsync();
            _logger.LogInformation("Linked dispatcher workflow to helpdesk-01");
        }

        _logger.LogInformation("Seeded dispatcher workflow: {Name} with 9 steps, 14 transitions", name);
    }

    private async Task<WorkflowDefinition?> SeedPasswordResetSubWorkflow()
    {
        const string name = "pw-reset-sub";

        var existing = await _context.WorkflowDefinitions
            .FirstOrDefaultAsync(w => w.Name == name);
        if (existing != null) return existing;

        var securityRules = await _context.Rulesets
            .FirstOrDefaultAsync(r => r.Name == "security-rules");
        var communicationRules = await _context.Rulesets
            .FirstOrDefaultAsync(r => r.Name == "communication-rules");

        var workflow = new WorkflowDefinition
        {
            Name = name,
            DisplayName = "Password Reset (Sub-Workflow)",
            Description = "Specialized password reset logic. Used as sub-workflow in dispatcher — no Trigger or Classify steps.",
            Version = "1.0.0",
            IsActive = true,
            IsBuiltIn = true
        };

        _context.WorkflowDefinitions.Add(workflow);
        await _context.SaveChangesAsync();

        // Steps: Validate → [Approval] → Execute → Notify → End-Success
        //                                        ↘ Escalate → End-Escalated
        var validate = new WorkflowStep
        {
            Name = "validate-request",
            DisplayName = "Validate Password Reset",
            StepType = StepType.Validate,
            ConfigurationJson = """{"checks": ["user_exists", "not_admin", "requester_authorized"]}""",
            PositionX = 100,
            PositionY = 200,
            SortOrder = 1,
            WorkflowDefinitionId = workflow.Id
        };

        var approveReset = new WorkflowStep
        {
            Name = "approve-reset",
            DisplayName = "Approve Password Reset",
            StepType = StepType.Approval,
            ConfigurationJson = """{"description_template": "Reset password for {{affected_user}}. Tool: ad-password-reset.", "auto_approve_threshold": 0.99, "timeout_minutes": 30, "timeout_action": "escalate", "context_fields_to_display": ["affected_user", "ticket_type", "confidence"]}""",
            PositionX = 250,
            PositionY = 200,
            SortOrder = 2,
            WorkflowDefinitionId = workflow.Id
        };

        var execute = new WorkflowStep
        {
            Name = "execute-reset",
            DisplayName = "Reset Password",
            StepType = StepType.Execute,
            ConfigurationJson = """{"capability": "ad-password-reset", "param_mapping": {"username": "affected_user", "ticket_number": "ticket_id"}}""",
            PositionX = 450,
            PositionY = 200,
            SortOrder = 3,
            WorkflowDefinitionId = workflow.Id
        };

        var notify = new WorkflowStep
        {
            Name = "notify-user",
            DisplayName = "Notify User",
            StepType = StepType.Notify,
            ConfigurationJson = """{"template": "password-reset-success", "channel": "ticket-comment", "includeTempPassword": true}""",
            PositionX = 700,
            PositionY = 200,
            SortOrder = 4,
            WorkflowDefinitionId = workflow.Id
        };

        var escalate = new WorkflowStep
        {
            Name = "escalate",
            DisplayName = "Escalate",
            StepType = StepType.Escalate,
            ConfigurationJson = """{"targetGroup": "Level 2 Support", "preserveWorkNotes": true}""",
            PositionX = 450,
            PositionY = 400,
            SortOrder = 5,
            WorkflowDefinitionId = workflow.Id
        };

        var endSuccess = new WorkflowStep
        {
            Name = "end-success",
            DisplayName = "Completed",
            StepType = StepType.End,
            ConfigurationJson = """{"status": "resolved", "resolution_code": "Automated - Password Reset"}""",
            PositionX = 950,
            PositionY = 200,
            SortOrder = 6,
            WorkflowDefinitionId = workflow.Id
        };

        var endEscalated = new WorkflowStep
        {
            Name = "end-escalated",
            DisplayName = "Escalated",
            StepType = StepType.End,
            ConfigurationJson = """{"status": "pending", "resolution_code": "Escalated"}""",
            PositionX = 700,
            PositionY = 400,
            SortOrder = 7,
            WorkflowDefinitionId = workflow.Id
        };

        _context.WorkflowSteps.AddRange(new[] { validate, approveReset, execute, notify, escalate, endSuccess, endEscalated });
        await _context.SaveChangesAsync();

        var transitions = new List<StepTransition>
        {
            new() { FromStepId = validate.Id, ToStepId = approveReset.Id, Condition = "valid == true", Label = "valid", OutputIndex = 0 },
            new() { FromStepId = validate.Id, ToStepId = escalate.Id, Condition = "valid == false", Label = "invalid", OutputIndex = 1 },
            new() { FromStepId = approveReset.Id, ToStepId = execute.Id, Condition = "outcome == 'approved'", Label = "approved", OutputIndex = 0 },
            new() { FromStepId = approveReset.Id, ToStepId = escalate.Id, Condition = "outcome == 'rejected'", Label = "rejected", OutputIndex = 1 },
            new() { FromStepId = execute.Id, ToStepId = notify.Id, Condition = "success == true", Label = "success", OutputIndex = 0 },
            new() { FromStepId = execute.Id, ToStepId = escalate.Id, Condition = "success == false", Label = "failed", OutputIndex = 1 },
            new() { FromStepId = notify.Id, ToStepId = endSuccess.Id, Label = "done", OutputIndex = 0 },
            new() { FromStepId = escalate.Id, ToStepId = endEscalated.Id, Label = "escalated", OutputIndex = 0 },
        };

        _context.StepTransitions.AddRange(transitions);

        // Step-level ruleset mappings
        if (securityRules != null)
        {
            _context.StepRulesetMappings.AddRange(new[]
            {
                new StepRulesetMapping { WorkflowStepId = validate.Id, RulesetId = securityRules.Id, Priority = 100, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = execute.Id, RulesetId = securityRules.Id, Priority = 100, IsEnabled = true },
            });
        }
        if (communicationRules != null)
        {
            _context.StepRulesetMappings.Add(
                new StepRulesetMapping { WorkflowStepId = notify.Id, RulesetId = communicationRules.Id, Priority = 100, IsEnabled = true }
            );
        }

        await _context.SaveChangesAsync();
        _logger.LogInformation("Seeded sub-workflow: {Name} with 7 steps", name);
        return workflow;
    }

    // ------------------------------------------------------------------
    // Group-membership and file-permissions sub-workflows (ADR-021: TD-020, TD-021)
    // ------------------------------------------------------------------

    internal const string GroupMembershipSubName = "group-membership-sub";
    internal const string FilePermissionsSubName = "file-permissions-sub";
    internal const string ActionGuardedVersion = "2.0.0";

    /// <summary>
    /// The 1.0.0 seed of the group-membership sub-workflow: (step name, step type, configuration JSON).
    /// A workflow whose steps still match this exactly is rebuilt by <see cref="UpgradeLegacySubWorkflowsAsync"/>.
    /// </summary>
    internal static readonly (string Name, StepType Type, string Config)[] LegacyGroupMembershipSteps =
    {
        ("validate-request", StepType.Validate, """{"checks": ["user_exists", "group_exists", "requester_authorized"]}"""),
        ("execute-group-change", StepType.Execute, """{"capability": "ad-group-add", "param_mapping": {"username": "affected_user", "group_name": "target_group", "ticket_number": "ticket_id"}}"""),
        ("notify-user", StepType.Notify, """{"template": "group-membership-success", "channel": "ticket-comment"}"""),
        ("escalate", StepType.Escalate, """{"targetGroup": "Level 2 Support", "preserveWorkNotes": true}"""),
        ("end-success", StepType.End, """{"status": "resolved", "resolution_code": "Automated - Group Membership Change"}"""),
        ("end-escalated", StepType.End, """{"status": "pending", "resolution_code": "Escalated"}"""),
    };

    /// <summary>The 1.0.0 seed of the file-permissions sub-workflow (see <see cref="LegacyGroupMembershipSteps"/>).</summary>
    internal static readonly (string Name, StepType Type, string Config)[] LegacyFilePermissionsSteps =
    {
        ("validate-request", StepType.Validate, """{"checks": ["user_exists", "path_exists", "requester_authorized"]}"""),
        ("execute-permissions", StepType.Execute, """{"capability": "ntfs-permission-grant", "action_params": {"permission": "read"}, "param_mapping": {"username": "affected_user", "path": "target_resource", "ticket_number": "ticket_id"}}"""),
        ("notify-user", StepType.Notify, """{"template": "file-permissions-success", "channel": "ticket-comment"}"""),
        ("escalate", StepType.Escalate, """{"targetGroup": "Level 2 Support", "preserveWorkNotes": true}"""),
        ("end-success", StepType.End, """{"status": "resolved", "resolution_code": "Automated - File Permissions Change"}"""),
        ("end-escalated", StepType.End, """{"status": "pending", "resolution_code": "Escalated"}"""),
    };

    /// <summary>The 1.0.0 transitions shared by both legacy sub-workflows: (from, to, condition).</summary>
    private static (string From, string To, string? Condition)[] LegacyTransitions(string executeStep) => new (string, string, string?)[]
    {
        ("validate-request", executeStep, "valid == true"),
        ("validate-request", "escalate", "valid == false"),
        (executeStep, "notify-user", "success == true"),
        (executeStep, "escalate", "success == false"),
        ("notify-user", "end-success", null),
        ("escalate", "end-escalated", null),
    };

    private async Task<WorkflowDefinition?> SeedGroupMembershipSubWorkflow()
    {
        var existing = await _context.WorkflowDefinitions
            .FirstOrDefaultAsync(w => w.Name == GroupMembershipSubName);
        if (existing != null) return existing;

        var workflow = new WorkflowDefinition
        {
            Name = GroupMembershipSubName,
            DisplayName = "Group Membership (Sub-Workflow)",
            Description = GroupMembershipDescription,
            Version = ActionGuardedVersion,
            IsActive = true,
            IsBuiltIn = true
        };

        _context.WorkflowDefinitions.Add(workflow);
        await _context.SaveChangesAsync();

        await AddGroupMembershipStepsAsync(workflow);
        _logger.LogInformation("Seeded sub-workflow: {Name} {Version}", GroupMembershipSubName, ActionGuardedVersion);
        return workflow;
    }

    private const string GroupMembershipDescription =
        "Adds a user to, or removes a user from, an AD group, as the classification's group_action says. " +
        "A human approves every change (ADR-021). Used as sub-workflow in dispatcher — no Trigger or Classify steps.";

    private const string FilePermissionsDescription =
        "Grants read or write (modify) access on a folder, as the classification's permission_level says. " +
        "A human approves every grant (ADR-021). Used as sub-workflow in dispatcher — no Trigger or Classify steps.";

    /// <summary>
    /// Steps of group-membership-sub 2.0.0:
    /// Validate → Approve → (add) Execute ad-group-add | (remove) Execute ad-group-remove → Notify → End;
    /// invalid, rejected, unknown direction or failure → Escalate.
    /// </summary>
    private async Task AddGroupMembershipStepsAsync(WorkflowDefinition workflow)
    {
        var securityRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "security-rules");
        var communicationRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "communication-rules");

        var validate = Step(workflow, "validate-request", "Validate Group Request", StepType.Validate, 100, 200, 1,
            """{"checks": ["user_exists", "group_exists", "not_admin", "requester_authorized", "allowed_values"], "allowed_values": {"group_action": ["add", "remove"]}}""");

        // No auto_approve_threshold: always a human (ADR-013 "week 1", ADR-021). Lower it in the customer copy if wanted.
        var approve = Step(workflow, "approve-group-change", "Approve Group Change", StepType.Approval, 250, 200, 2,
            """{"description_template": "Group change: {{group_action}} user {{affected_user}} - group {{target_group}} (add grants membership, remove revokes it). Tool: ad-group-{{group_action}}.", "timeout_minutes": 60, "timeout_action": "escalate", "context_fields_to_display": ["group_action", "affected_user", "target_group", "ticket_type", "confidence"]}""");

        var executeAdd = Step(workflow, "execute-group-add", "Add To Group", StepType.Execute, 450, 120, 3,
            """{"capability": "ad-group-add", "param_mapping": {"username": "affected_user", "group_name": "target_group", "ticket_number": "ticket_id"}}""");

        var executeRemove = Step(workflow, "execute-group-remove", "Remove From Group", StepType.Execute, 450, 280, 4,
            """{"capability": "ad-group-remove", "param_mapping": {"username": "affected_user", "group_name": "target_group", "ticket_number": "ticket_id"}}""");

        var notify = Step(workflow, "notify-user", "Notify User", StepType.Notify, 700, 200, 5,
            """{"template": "group-membership-success", "channel": "ticket-comment"}""");

        var escalate = Step(workflow, "escalate", "Escalate", StepType.Escalate, 450, 450, 6,
            """{"targetGroup": "Level 2 Support", "preserveWorkNotes": true}""");

        var endSuccess = Step(workflow, "end-success", "Completed", StepType.End, 950, 200, 7,
            """{"status": "resolved", "resolution_code": "Automated - Group Membership Change"}""");

        var endEscalated = Step(workflow, "end-escalated", "Escalated", StepType.End, 700, 450, 8,
            """{"status": "pending", "resolution_code": "Escalated"}""");

        _context.WorkflowSteps.AddRange(new[] { validate, approve, executeAdd, executeRemove, notify, escalate, endSuccess, endEscalated });
        await _context.SaveChangesAsync();

        _context.StepTransitions.AddRange(new List<StepTransition>
        {
            new() { FromStepId = validate.Id, ToStepId = approve.Id, Condition = "valid == true", Label = "valid", OutputIndex = 0 },
            new() { FromStepId = validate.Id, ToStepId = escalate.Id, Condition = "valid == false", Label = "invalid", OutputIndex = 1 },
            new() { FromStepId = approve.Id, ToStepId = executeAdd.Id, Condition = "outcome == 'approved' and group_action == 'add'", Label = "add", OutputIndex = 0, SortOrder = 0 },
            new() { FromStepId = approve.Id, ToStepId = executeRemove.Id, Condition = "outcome == 'approved' and group_action == 'remove'", Label = "remove", OutputIndex = 0, SortOrder = 1 },
            // Rejected, or approved with an unknown direction: escalate rather than fall through to "completed".
            // One transition, because (FromStepId, ToStepId, OutputIndex) is unique.
            new() { FromStepId = approve.Id, ToStepId = escalate.Id, Condition = "outcome == 'rejected' or outcome == 'approved' and group_action != 'add' and group_action != 'remove'", Label = "rejected", OutputIndex = 1, SortOrder = 2 },
            new() { FromStepId = executeAdd.Id, ToStepId = notify.Id, Condition = "success == true", Label = "success", OutputIndex = 0 },
            new() { FromStepId = executeAdd.Id, ToStepId = escalate.Id, Condition = "success == false", Label = "failed", OutputIndex = 1 },
            new() { FromStepId = executeRemove.Id, ToStepId = notify.Id, Condition = "success == true", Label = "success", OutputIndex = 0 },
            new() { FromStepId = executeRemove.Id, ToStepId = escalate.Id, Condition = "success == false", Label = "failed", OutputIndex = 1 },
            new() { FromStepId = notify.Id, ToStepId = endSuccess.Id, Label = "done", OutputIndex = 0 },
            new() { FromStepId = escalate.Id, ToStepId = endEscalated.Id, Label = "escalated", OutputIndex = 0 },
        });

        MapStepRulesets(securityRules, validate, executeAdd, executeRemove);
        MapStepRulesets(communicationRules, notify);
        await _context.SaveChangesAsync();
    }

    private async Task<WorkflowDefinition?> SeedFilePermissionsSubWorkflow()
    {
        var existing = await _context.WorkflowDefinitions
            .FirstOrDefaultAsync(w => w.Name == FilePermissionsSubName);
        if (existing != null) return existing;

        var workflow = new WorkflowDefinition
        {
            Name = FilePermissionsSubName,
            DisplayName = "File Permissions (Sub-Workflow)",
            Description = FilePermissionsDescription,
            Version = ActionGuardedVersion,
            IsActive = true,
            IsBuiltIn = true
        };

        _context.WorkflowDefinitions.Add(workflow);
        await _context.SaveChangesAsync();

        await AddFilePermissionsStepsAsync(workflow);
        _logger.LogInformation("Seeded sub-workflow: {Name} {Version}", FilePermissionsSubName, ActionGuardedVersion);
        return workflow;
    }

    /// <summary>
    /// Steps of file-permissions-sub 2.0.0:
    /// Validate (level read|write) → Approve → Execute ntfs-permission-grant (permission ← permission_level) → Notify → End;
    /// invalid, rejected or failure → Escalate.
    /// </summary>
    private async Task AddFilePermissionsStepsAsync(WorkflowDefinition workflow)
    {
        var securityRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "security-rules");
        var communicationRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "communication-rules");

        var validate = Step(workflow, "validate-request", "Validate Permissions Request", StepType.Validate, 100, 200, 1,
            """{"checks": ["user_exists", "path_exists", "not_admin", "requester_authorized", "allowed_values"], "allowed_values": {"permission_level": ["read", "write"]}}""");

        // No auto_approve_threshold: always a human (ADR-013 "week 1", ADR-021).
        var approve = Step(workflow, "approve-permission-grant", "Approve Permission Grant", StepType.Approval, 250, 200, 2,
            """{"description_template": "Grant {{permission_level}} access on {{target_resource}} to user {{affected_user}} (read = read-only, write = modify). Tool: ntfs-permission-grant.", "timeout_minutes": 60, "timeout_action": "escalate", "context_fields_to_display": ["permission_level", "target_resource", "affected_user", "ticket_type", "confidence"]}""");

        // No static "permission": the level comes from the classification and the validate step bounds it
        var execute = Step(workflow, "execute-permissions", "Set File Permissions", StepType.Execute, 450, 200, 3,
            """{"capability": "ntfs-permission-grant", "param_mapping": {"username": "affected_user", "path": "target_resource", "permission": "permission_level", "ticket_number": "ticket_id"}}""");

        var notify = Step(workflow, "notify-user", "Notify User", StepType.Notify, 700, 200, 4,
            """{"template": "file-permissions-success", "channel": "ticket-comment"}""");

        var escalate = Step(workflow, "escalate", "Escalate", StepType.Escalate, 450, 400, 5,
            """{"targetGroup": "Level 2 Support", "preserveWorkNotes": true}""");

        var endSuccess = Step(workflow, "end-success", "Completed", StepType.End, 950, 200, 6,
            """{"status": "resolved", "resolution_code": "Automated - File Permissions Change"}""");

        var endEscalated = Step(workflow, "end-escalated", "Escalated", StepType.End, 700, 400, 7,
            """{"status": "pending", "resolution_code": "Escalated"}""");

        _context.WorkflowSteps.AddRange(new[] { validate, approve, execute, notify, escalate, endSuccess, endEscalated });
        await _context.SaveChangesAsync();

        _context.StepTransitions.AddRange(new List<StepTransition>
        {
            new() { FromStepId = validate.Id, ToStepId = approve.Id, Condition = "valid == true", Label = "valid", OutputIndex = 0 },
            new() { FromStepId = validate.Id, ToStepId = escalate.Id, Condition = "valid == false", Label = "invalid", OutputIndex = 1 },
            new() { FromStepId = approve.Id, ToStepId = execute.Id, Condition = "outcome == 'approved'", Label = "approved", OutputIndex = 0 },
            new() { FromStepId = approve.Id, ToStepId = escalate.Id, Condition = "outcome == 'rejected'", Label = "rejected", OutputIndex = 1 },
            new() { FromStepId = execute.Id, ToStepId = notify.Id, Condition = "success == true", Label = "success", OutputIndex = 0 },
            new() { FromStepId = execute.Id, ToStepId = escalate.Id, Condition = "success == false", Label = "failed", OutputIndex = 1 },
            new() { FromStepId = notify.Id, ToStepId = endSuccess.Id, Label = "done", OutputIndex = 0 },
            new() { FromStepId = escalate.Id, ToStepId = endEscalated.Id, Label = "escalated", OutputIndex = 0 },
        });

        MapStepRulesets(securityRules, validate, execute);
        MapStepRulesets(communicationRules, notify);
        await _context.SaveChangesAsync();
    }

    private static WorkflowStep Step(WorkflowDefinition workflow, string name, string displayName, StepType type,
        int x, int y, int sortOrder, string configurationJson) => new()
        {
            Name = name,
            DisplayName = displayName,
            StepType = type,
            ConfigurationJson = configurationJson,
            PositionX = x,
            PositionY = y,
            SortOrder = sortOrder,
            WorkflowDefinitionId = workflow.Id
        };

    private void MapStepRulesets(Ruleset? ruleset, params WorkflowStep[] steps)
    {
        if (ruleset == null) return;
        foreach (var step in steps)
        {
            _context.StepRulesetMappings.Add(new StepRulesetMapping
            {
                WorkflowStepId = step.Id,
                RulesetId = ruleset.Id,
                Priority = 100,
                IsEnabled = true
            });
        }
    }

    /// <summary>
    /// Brings databases seeded before ADR-021 up to the 2.0.0 group-membership and file-permissions
    /// sub-workflows. Covers the built-in workflow and its "customer-" copy (which the agent runs).
    /// A workflow is rebuilt only while its steps and transitions are still exactly the 1.0.0 seed;
    /// one an operator has edited is left alone and a warning is logged. The workflow row and its id
    /// are kept, so dispatcher SubWorkflow references stay valid.
    /// </summary>
    internal async Task UpgradeLegacySubWorkflowsAsync()
    {
        await UpgradeIfLegacyAsync(GroupMembershipSubName, LegacyGroupMembershipSteps, "execute-group-change",
            GroupMembershipDescription, AddGroupMembershipStepsAsync);
        await UpgradeIfLegacyAsync(FilePermissionsSubName, LegacyFilePermissionsSteps, "execute-permissions",
            FilePermissionsDescription, AddFilePermissionsStepsAsync);
    }

    private async Task UpgradeIfLegacyAsync(
        string builtInName,
        (string Name, StepType Type, string Config)[] legacySteps,
        string legacyExecuteStep,
        string description,
        Func<WorkflowDefinition, Task> addSteps)
    {
        // What the 1.0.0 seed mapped: security-rules on validate and execute, communication-rules on notify
        var securityRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "security-rules");
        var communicationRules = await _context.Rulesets.FirstOrDefaultAsync(r => r.Name == "communication-rules");
        var legacyMappings = new Dictionary<string, Guid?>
        {
            ["validate-request"] = securityRules?.Id,
            [legacyExecuteStep] = securityRules?.Id,
            ["notify-user"] = communicationRules?.Id,
        };

        foreach (var name in new[] { builtInName, $"customer-{builtInName}" })
        {
            var workflow = await _context.WorkflowDefinitions
                .Include(w => w.Steps).ThenInclude(s => s.OutgoingTransitions).ThenInclude(t => t.ToStep)
                .Include(w => w.Steps).ThenInclude(s => s.RulesetMappings)
                .FirstOrDefaultAsync(w => w.Name == name);
            if (workflow == null || workflow.Version == ActionGuardedVersion)
                continue;

            if (!MatchesLegacy(workflow, legacySteps, LegacyTransitions(legacyExecuteStep), legacyMappings))
            {
                _logger.LogWarning(
                    "Workflow {Name} differs from the 1.0.0 seed, so it was not upgraded to {Version}. " +
                    "Review it against ADR-021 (TD-020/TD-021): it may add on removal requests, grant read on write " +
                    "requests, and has no action approval.", name, ActionGuardedVersion);
                continue;
            }

            // One transaction per workflow where the provider supports it: a failure leaves the 1.0.0 workflow,
            // never a half-built one. Version is written last, so a partial in-memory run is not marked done.
            await using var tx = _context.Database.IsRelational()
                ? await _context.Database.BeginTransactionAsync()
                : null;

            var steps = workflow.Steps.ToList();
            var stepIds = steps.Select(s => s.Id).ToHashSet();
            var transitions = await _context.StepTransitions
                .Where(t => stepIds.Contains(t.FromStepId) || stepIds.Contains(t.ToStepId))
                .ToListAsync();
            _context.StepTransitions.RemoveRange(transitions);
            _context.StepRulesetMappings.RemoveRange(steps.SelectMany(s => s.RulesetMappings));
            await _context.SaveChangesAsync();
            _context.WorkflowSteps.RemoveRange(steps);
            await _context.SaveChangesAsync();

            await addSteps(workflow);

            workflow.Version = ActionGuardedVersion;
            workflow.Description = description;
            workflow.UpdatedAt = DateTime.UtcNow;
            await _context.SaveChangesAsync();

            if (tx != null)
                await tx.CommitAsync();
            _logger.LogInformation("Upgraded workflow {Name} to {Version} (ADR-021)", name, ActionGuardedVersion);
        }
    }

    private static bool MatchesLegacy(
        WorkflowDefinition workflow,
        (string Name, StepType Type, string Config)[] legacySteps,
        (string From, string To, string? Condition)[] legacyTransitions,
        IReadOnlyDictionary<string, Guid?> legacyMappings)
    {
        if (workflow.Steps.Count != legacySteps.Length)
            return false;

        foreach (var (name, type, config) in legacySteps)
        {
            var step = workflow.Steps.FirstOrDefault(s => s.Name == name);
            if (step == null || step.StepType != type || !JsonEquivalent(step.ConfigurationJson, config))
                return false;

            // An added, removed or disabled ruleset counts as an operator edit
            legacyMappings.TryGetValue(name, out var expectedRuleset);
            var mappings = step.RulesetMappings.ToList();
            if (expectedRuleset == null)
            {
                if (mappings.Count != 0)
                    return false;
            }
            else if (mappings.Count != 1 || mappings[0].RulesetId != expectedRuleset
                     || !mappings[0].IsEnabled || mappings[0].Priority != 100)
            {
                return false;
            }
        }

        var actual = workflow.Steps
            .SelectMany(s => s.OutgoingTransitions.Select(t => (From: s.Name, To: t.ToStep?.Name ?? "", Condition: NormaliseCondition(t.Condition))))
            .OrderBy(t => t.From).ThenBy(t => t.To).ThenBy(t => t.Condition)
            .ToList();
        var expected = legacyTransitions
            .Select(t => (t.From, t.To, Condition: NormaliseCondition(t.Condition)))
            .OrderBy(t => t.From).ThenBy(t => t.To).ThenBy(t => t.Condition)
            .ToList();
        return actual.SequenceEqual(expected);
    }

    private static string NormaliseCondition(string? condition) =>
        string.IsNullOrWhiteSpace(condition) ? string.Empty : condition.Trim();

    /// <summary>Compares two JSON documents structurally (whitespace and property order ignored).</summary>
    private static bool JsonEquivalent(string? a, string? b)
    {
        if (string.IsNullOrWhiteSpace(a) || string.IsNullOrWhiteSpace(b))
            return string.IsNullOrWhiteSpace(a) && string.IsNullOrWhiteSpace(b);
        try
        {
            using var da = JsonDocument.Parse(a);
            using var db = JsonDocument.Parse(b);
            return JsonElementEquals(da.RootElement, db.RootElement);
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static bool JsonElementEquals(JsonElement a, JsonElement b)
    {
        if (a.ValueKind != b.ValueKind) return false;
        switch (a.ValueKind)
        {
            case JsonValueKind.Object:
                var pa = a.EnumerateObject().OrderBy(p => p.Name, StringComparer.Ordinal).ToList();
                var pb = b.EnumerateObject().OrderBy(p => p.Name, StringComparer.Ordinal).ToList();
                return pa.Count == pb.Count
                    && pa.Zip(pb).All(x => x.First.Name == x.Second.Name && JsonElementEquals(x.First.Value, x.Second.Value));
            case JsonValueKind.Array:
                var ea = a.EnumerateArray().ToList();
                var eb = b.EnumerateArray().ToList();
                return ea.Count == eb.Count && ea.Zip(eb).All(x => JsonElementEquals(x.First, x.Second));
            default:
                return a.GetRawText() == b.GetRawText();
        }
    }

    private async Task<WorkflowDefinition?> SeedSoftwareInstallSubWorkflow()
    {
        const string name = "software-install-sub";

        var existing = await _context.WorkflowDefinitions
            .FirstOrDefaultAsync(w => w.Name == name);
        if (existing != null) return existing;

        var exampleSet = await _context.ExampleSets
            .FirstOrDefaultAsync(e => e.Name == "software-install-examples");

        var workflow = new WorkflowDefinition
        {
            Name = name,
            DisplayName = "Software Install (Sub-Workflow)",
            Description = "Automated software installation with catalog validation and user clarification. Verifies software against approved catalog, resolves computer name, and executes remote install.",
            Version = "1.0.0",
            ExampleSetId = exampleSet?.Id,
            IsActive = true,
            IsBuiltIn = true
        };

        _context.WorkflowDefinitions.Add(workflow);
        await _context.SaveChangesAsync();

        // Steps
        var queryUserInfo = new WorkflowStep
        {
            Name = "query-user-info",
            DisplayName = "Query User Info",
            StepType = StepType.Query,
            ConfigurationJson = """{"query_type": "ad_user", "store_as": "user_info"}""",
            PositionX = 100,
            PositionY = 200,
            SortOrder = 1,
            WorkflowDefinitionId = workflow.Id
        };

        var classifyRequest = new WorkflowStep
        {
            Name = "classify-request",
            DisplayName = "Classify Request",
            StepType = StepType.Classify,
            ConfigurationJson = """{"use_example_set": "software-install-examples", "extract_fields": ["software_name", "computer_name", "confidence"]}""",
            PositionX = 300,
            PositionY = 200,
            SortOrder = 2,
            WorkflowDefinitionId = workflow.Id
        };

        var resolveSoftware = new WorkflowStep
        {
            Name = "resolve-software",
            DisplayName = "Resolve Software",
            StepType = StepType.Classify,
            ConfigurationJson = """{"use_example_set": "approved-software-catalog", "extract_fields": ["matched_software", "install_command", "match_confidence"], "query_prompt": "Match the requested software '{{software_name}}' against the approved catalog. Return the best match or 'no_match' if not found."}""",
            PositionX = 500,
            PositionY = 200,
            SortOrder = 3,
            WorkflowDefinitionId = workflow.Id
        };

        var clarifySoftware = new WorkflowStep
        {
            Name = "clarify-software",
            DisplayName = "Clarify Software",
            StepType = StepType.Clarify,
            ConfigurationJson = """{"question_template": "I'd like to help install software for you. Could you please specify which software you need? Here are some options from our approved catalog:\n\n• Google Chrome\n• Mozilla Firefox\n• Visual Studio Code\n• 7-Zip\n• Notepad++\n• PuTTY\n• Adobe Acrobat Reader\n• VLC Media Player\n\nPlease let me know which one you'd like installed.", "set_ticket_state": "awaiting_info", "store_reply_as": "software_clarification"}""",
            PositionX = 500,
            PositionY = 400,
            SortOrder = 4,
            WorkflowDefinitionId = workflow.Id
        };

        var resolveComputer = new WorkflowStep
        {
            Name = "resolve-computer",
            DisplayName = "Resolve Computer",
            StepType = StepType.Classify,
            ConfigurationJson = """{"query_prompt": "Extract the computer name from the ticket. The user info shows: {{user_info}}. The ticket mentions: {{computer_name}}. If no computer name is provided, return 'unknown'.", "extract_fields": ["resolved_computer", "computer_confidence"]}""",
            PositionX = 700,
            PositionY = 200,
            SortOrder = 5,
            WorkflowDefinitionId = workflow.Id
        };

        var clarifyComputer = new WorkflowStep
        {
            Name = "clarify-computer",
            DisplayName = "Clarify Computer",
            StepType = StepType.Clarify,
            ConfigurationJson = """{"question_template": "I can help install {{matched_software}} for you. Could you please provide the name of the computer where you'd like it installed? You can find your computer name by right-clicking 'This PC' and selecting 'Properties'.", "set_ticket_state": "awaiting_info", "store_reply_as": "computer_clarification"}""",
            PositionX = 700,
            PositionY = 400,
            SortOrder = 6,
            WorkflowDefinitionId = workflow.Id
        };

        var lookupComputer = new WorkflowStep
        {
            Name = "lookup-computer",
            DisplayName = "Lookup Computer",
            StepType = StepType.Query,
            ConfigurationJson = """{"query_type": "custom", "endpoint": "ad-computer-lookup", "params": {"computer_name": "{{resolved_computer}}"}, "store_as": "computer_info"}""",
            PositionX = 900,
            PositionY = 200,
            SortOrder = 7,
            WorkflowDefinitionId = workflow.Id
        };

        var validateInstall = new WorkflowStep
        {
            Name = "validate-install",
            DisplayName = "Validate Install",
            StepType = StepType.Validate,
            ConfigurationJson = """{"checks": ["software_in_catalog", "computer_exists", "computer_reachable"]}""",
            PositionX = 1100,
            PositionY = 200,
            SortOrder = 8,
            WorkflowDefinitionId = workflow.Id
        };

        var approveInstall = new WorkflowStep
        {
            Name = "approve-install",
            DisplayName = "Approve Install",
            StepType = StepType.Approval,
            ConfigurationJson = """{"description_template": "Install {{matched_software}} on {{resolved_computer}} for {{affected_user}}. Command: {{install_command}}", "auto_approve_threshold": 0.95, "timeout_minutes": 60, "timeout_action": "escalate", "context_fields_to_display": ["matched_software", "resolved_computer", "affected_user", "install_command"]}""",
            PositionX = 1300,
            PositionY = 200,
            SortOrder = 9,
            WorkflowDefinitionId = workflow.Id
        };

        var executeInstall = new WorkflowStep
        {
            Name = "execute-install",
            DisplayName = "Execute Install",
            StepType = StepType.Execute,
            ConfigurationJson = """{"capability": "remote-software-install", "param_mapping": {"computer_name": "resolved_computer", "install_command": "install_command", "software_name": "matched_software", "ticket_number": "ticket_id"}}""",
            PositionX = 1500,
            PositionY = 200,
            SortOrder = 10,
            WorkflowDefinitionId = workflow.Id
        };

        var notifyUser = new WorkflowStep
        {
            Name = "notify-user",
            DisplayName = "Notify User",
            StepType = StepType.Notify,
            ConfigurationJson = """{"template": "software-install-success", "channel": "ticket-comment"}""",
            PositionX = 1700,
            PositionY = 200,
            SortOrder = 11,
            WorkflowDefinitionId = workflow.Id
        };

        var escalate = new WorkflowStep
        {
            Name = "escalate",
            DisplayName = "Escalate",
            StepType = StepType.Escalate,
            ConfigurationJson = """{"targetGroup": "Level 2 Support", "preserveWorkNotes": true}""",
            PositionX = 1100,
            PositionY = 500,
            SortOrder = 12,
            WorkflowDefinitionId = workflow.Id
        };

        var endSuccess = new WorkflowStep
        {
            Name = "end-success",
            DisplayName = "Completed",
            StepType = StepType.End,
            ConfigurationJson = """{"status": "resolved", "resolution_code": "Automated - Software Install"}""",
            PositionX = 1900,
            PositionY = 200,
            SortOrder = 13,
            WorkflowDefinitionId = workflow.Id
        };

        var endEscalated = new WorkflowStep
        {
            Name = "end-escalated",
            DisplayName = "Escalated",
            StepType = StepType.End,
            ConfigurationJson = """{"status": "pending", "resolution_code": "Escalated"}""",
            PositionX = 1300,
            PositionY = 500,
            SortOrder = 14,
            WorkflowDefinitionId = workflow.Id
        };

        _context.WorkflowSteps.AddRange(new[]
        {
            queryUserInfo, classifyRequest, resolveSoftware, clarifySoftware,
            resolveComputer, clarifyComputer, lookupComputer, validateInstall,
            approveInstall, executeInstall, notifyUser, escalate,
            endSuccess, endEscalated
        });
        await _context.SaveChangesAsync();

        // Transitions
        var transitions = new List<StepTransition>
        {
            // query-user-info → classify-request
            new() { FromStepId = queryUserInfo.Id, ToStepId = classifyRequest.Id,
                    Label = "start", OutputIndex = 0 },

            // classify-request → resolve-software (confidence >= 0.7)
            new() { FromStepId = classifyRequest.Id, ToStepId = resolveSoftware.Id,
                    Condition = "confidence >= 0.7", Label = "identified", OutputIndex = 0 },

            // classify-request → clarify-software (confidence < 0.7)
            new() { FromStepId = classifyRequest.Id, ToStepId = clarifySoftware.Id,
                    Condition = "confidence < 0.7", Label = "need-clarification", OutputIndex = 1 },

            // clarify-software → resolve-software
            new() { FromStepId = clarifySoftware.Id, ToStepId = resolveSoftware.Id,
                    Label = "clarified", OutputIndex = 0 },

            // resolve-software → resolve-computer (match_confidence >= 0.7)
            new() { FromStepId = resolveSoftware.Id, ToStepId = resolveComputer.Id,
                    Condition = "match_confidence >= 0.7", Label = "software-matched", OutputIndex = 0 },

            // resolve-software → clarify-software (match_confidence < 0.7)
            new() { FromStepId = resolveSoftware.Id, ToStepId = clarifySoftware.Id,
                    Condition = "match_confidence < 0.7", Label = "no-match", OutputIndex = 1 },

            // resolve-computer → lookup-computer (computer_confidence >= 0.7)
            new() { FromStepId = resolveComputer.Id, ToStepId = lookupComputer.Id,
                    Condition = "computer_confidence >= 0.7", Label = "computer-identified", OutputIndex = 0 },

            // resolve-computer → clarify-computer (computer_confidence < 0.7)
            new() { FromStepId = resolveComputer.Id, ToStepId = clarifyComputer.Id,
                    Condition = "computer_confidence < 0.7", Label = "need-computer", OutputIndex = 1 },

            // clarify-computer → lookup-computer
            new() { FromStepId = clarifyComputer.Id, ToStepId = lookupComputer.Id,
                    Label = "computer-clarified", OutputIndex = 0 },

            // lookup-computer → validate-install (computer found)
            new() { FromStepId = lookupComputer.Id, ToStepId = validateInstall.Id,
                    Condition = "computer_info.found == true", Label = "computer-found", OutputIndex = 0 },

            // lookup-computer → escalate (computer not found)
            new() { FromStepId = lookupComputer.Id, ToStepId = escalate.Id,
                    Condition = "computer_info.found == false", Label = "computer-not-found", OutputIndex = 1 },

            // validate-install → approve-install (valid)
            new() { FromStepId = validateInstall.Id, ToStepId = approveInstall.Id,
                    Condition = "valid == true", Label = "valid", OutputIndex = 0 },

            // validate-install → escalate (invalid)
            new() { FromStepId = validateInstall.Id, ToStepId = escalate.Id,
                    Condition = "valid == false", Label = "invalid", OutputIndex = 1 },

            // approve-install → execute-install (approved)
            new() { FromStepId = approveInstall.Id, ToStepId = executeInstall.Id,
                    Condition = "outcome == 'approved'", Label = "approved", OutputIndex = 0 },

            // approve-install → escalate (rejected)
            new() { FromStepId = approveInstall.Id, ToStepId = escalate.Id,
                    Condition = "outcome == 'rejected'", Label = "rejected", OutputIndex = 1 },

            // execute-install → notify-user (success)
            new() { FromStepId = executeInstall.Id, ToStepId = notifyUser.Id,
                    Condition = "success == true", Label = "success", OutputIndex = 0 },

            // execute-install → escalate (failed)
            new() { FromStepId = executeInstall.Id, ToStepId = escalate.Id,
                    Condition = "success == false", Label = "failed", OutputIndex = 1 },

            // notify-user → end-success
            new() { FromStepId = notifyUser.Id, ToStepId = endSuccess.Id,
                    Label = "done", OutputIndex = 0 },

            // escalate → end-escalated
            new() { FromStepId = escalate.Id, ToStepId = endEscalated.Id,
                    Label = "escalated", OutputIndex = 0 },
        };

        _context.StepTransitions.AddRange(transitions);
        await _context.SaveChangesAsync();

        // Step-level ruleset mappings
        var softwareInstallRules = await _context.Rulesets
            .FirstOrDefaultAsync(r => r.Name == "software-install-rules");
        var securityRules = await _context.Rulesets
            .FirstOrDefaultAsync(r => r.Name == "security-rules");

        if (softwareInstallRules != null)
        {
            _context.StepRulesetMappings.AddRange(new[]
            {
                new StepRulesetMapping { WorkflowStepId = classifyRequest.Id, RulesetId = softwareInstallRules.Id, Priority = 100, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = resolveSoftware.Id, RulesetId = softwareInstallRules.Id, Priority = 100, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = clarifySoftware.Id, RulesetId = softwareInstallRules.Id, Priority = 100, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = clarifyComputer.Id, RulesetId = softwareInstallRules.Id, Priority = 100, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = validateInstall.Id, RulesetId = softwareInstallRules.Id, Priority = 100, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = executeInstall.Id, RulesetId = softwareInstallRules.Id, Priority = 100, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = notifyUser.Id, RulesetId = softwareInstallRules.Id, Priority = 100, IsEnabled = true },
            });
        }

        if (securityRules != null)
        {
            _context.StepRulesetMappings.AddRange(new[]
            {
                new StepRulesetMapping { WorkflowStepId = validateInstall.Id, RulesetId = securityRules.Id, Priority = 200, IsEnabled = true },
                new StepRulesetMapping { WorkflowStepId = executeInstall.Id, RulesetId = securityRules.Id, Priority = 200, IsEnabled = true },
            });
        }

        await _context.SaveChangesAsync();

        _logger.LogInformation("Seeded sub-workflow: {Name} with 14 steps and 19 transitions", name);
        return workflow;
    }

    /// <summary>
    /// Creates editable "Customer" copies of all built-in workflows.
    /// Users get working copies out of the box while retaining read-only references.
    /// </summary>
    private async Task CreateCustomerCopiesAsync()
    {
        var builtInWorkflows = await _context.WorkflowDefinitions
            .Include(w => w.Steps)
                .ThenInclude(s => s.OutgoingTransitions)
            .Include(w => w.Steps)
                .ThenInclude(s => s.RulesetMappings)
            .Include(w => w.RulesetMappings)
            .Where(w => w.IsBuiltIn)
            .ToListAsync();

        if (!builtInWorkflows.Any()) return;

        // Track original display names before renaming
        var originalDisplayNames = builtInWorkflows.ToDictionary(
            w => w.Name,
            w => w.DisplayName ?? w.Name);

        // Step 1: Rename built-in workflows with "Read-Only - " prefix
        foreach (var workflow in builtInWorkflows)
        {
            if (workflow.DisplayName != null && workflow.DisplayName.StartsWith("Read-Only - "))
                continue;

            var displayName = workflow.DisplayName ?? workflow.Name;
            // Store the original before we overwrite it
            originalDisplayNames[workflow.Name] = displayName;
            workflow.DisplayName = $"Read-Only - {displayName}";
        }

        await _context.SaveChangesAsync();

        // Step 2: Create customer copies
        var customerWorkflows = new Dictionary<string, WorkflowDefinition>();

        foreach (var builtIn in builtInWorkflows)
        {
            var customerName = $"customer-{builtIn.Name}";

            // Idempotency: skip if customer copy already exists
            var existingCustomer = await _context.WorkflowDefinitions
                .FirstOrDefaultAsync(w => w.Name == customerName);
            if (existingCustomer != null)
            {
                customerWorkflows[builtIn.Name] = existingCustomer;
                _logger.LogDebug("Customer copy already exists: {Name}", customerName);
                continue;
            }

            var customerWorkflow = new WorkflowDefinition
            {
                Name = customerName,
                DisplayName = $"Customer - {originalDisplayNames[builtIn.Name]}",
                Description = builtIn.Description,
                Version = builtIn.Version,
                TriggerType = builtIn.TriggerType,
                TriggerConfigJson = builtIn.TriggerConfigJson,
                ExampleSetId = builtIn.ExampleSetId,
                IsBuiltIn = false,
                IsActive = true
            };

            _context.WorkflowDefinitions.Add(customerWorkflow);
            await _context.SaveChangesAsync();

            // Deep copy steps — track old step ID → new step ID
            var stepMapping = new Dictionary<Guid, Guid>();

            foreach (var builtInStep in builtIn.Steps.OrderBy(s => s.SortOrder))
            {
                var customerStep = new WorkflowStep
                {
                    Name = builtInStep.Name,
                    DisplayName = builtInStep.DisplayName,
                    StepType = builtInStep.StepType,
                    ConfigurationJson = builtInStep.ConfigurationJson,
                    PositionX = builtInStep.PositionX,
                    PositionY = builtInStep.PositionY,
                    DrawflowNodeId = builtInStep.DrawflowNodeId,
                    SortOrder = builtInStep.SortOrder,
                    WorkflowDefinitionId = customerWorkflow.Id
                };

                _context.WorkflowSteps.Add(customerStep);
                await _context.SaveChangesAsync();

                stepMapping[builtInStep.Id] = customerStep.Id;

                // Deep copy step-level ruleset mappings
                foreach (var srm in builtInStep.RulesetMappings)
                {
                    _context.StepRulesetMappings.Add(new StepRulesetMapping
                    {
                        WorkflowStepId = customerStep.Id,
                        RulesetId = srm.RulesetId,
                        Priority = srm.Priority,
                        IsEnabled = srm.IsEnabled
                    });
                }
            }

            // Deep copy transitions — remap FromStepId and ToStepId
            foreach (var builtInStep in builtIn.Steps)
            {
                foreach (var transition in builtInStep.OutgoingTransitions)
                {
                    if (stepMapping.ContainsKey(transition.FromStepId) &&
                        stepMapping.ContainsKey(transition.ToStepId))
                    {
                        _context.StepTransitions.Add(new StepTransition
                        {
                            FromStepId = stepMapping[transition.FromStepId],
                            ToStepId = stepMapping[transition.ToStepId],
                            Label = transition.Label,
                            Condition = transition.Condition,
                            OutputIndex = transition.OutputIndex,
                            InputIndex = transition.InputIndex,
                            SortOrder = transition.SortOrder
                        });
                    }
                }
            }

            // Deep copy workflow-level ruleset mappings
            foreach (var wrm in builtIn.RulesetMappings)
            {
                _context.WorkflowRulesetMappings.Add(new WorkflowRulesetMapping
                {
                    WorkflowDefinitionId = customerWorkflow.Id,
                    RulesetId = wrm.RulesetId,
                    Priority = wrm.Priority,
                    IsEnabled = wrm.IsEnabled
                });
            }

            await _context.SaveChangesAsync();
            customerWorkflows[builtIn.Name] = customerWorkflow;

            _logger.LogInformation(
                "Created customer copy: {CustomerName} from {BuiltInName} with {StepCount} steps",
                customerName, builtIn.Name, builtIn.Steps.Count);
        }

        // Step 3: Remap SubWorkflow references in customer dispatcher
        if (customerWorkflows.TryGetValue("it-dispatch", out var customerDispatcher))
        {
            var dispatcherSteps = await _context.WorkflowSteps
                .Where(s => s.WorkflowDefinitionId == customerDispatcher.Id &&
                            s.StepType == StepType.SubWorkflow)
                .ToListAsync();

            foreach (var step in dispatcherSteps)
            {
                if (string.IsNullOrEmpty(step.ConfigurationJson)) continue;

                using var doc = JsonDocument.Parse(step.ConfigurationJson);
                var root = doc.RootElement;

                if (root.TryGetProperty("workflow_name", out var nameEl))
                {
                    var originalSubName = nameEl.GetString();
                    if (originalSubName != null &&
                        customerWorkflows.TryGetValue(originalSubName, out var customerSub))
                    {
                        step.ConfigurationJson = JsonSerializer.Serialize(new
                        {
                            workflow_id = customerSub.Id.ToString(),
                            workflow_name = customerSub.Name
                        });

                        _logger.LogInformation(
                            "Remapped SubWorkflow step {StepName}: {Original} -> {Customer}",
                            step.Name, originalSubName, customerSub.Name);
                    }
                }
            }

            await _context.SaveChangesAsync();
        }

        // Step 4: Point helpdesk-01 to customer dispatcher
        if (customerWorkflows.TryGetValue("it-dispatch", out var dispatcherForAgent))
        {
            var agent = await _context.Agents.FirstOrDefaultAsync(a => a.Name == "helpdesk-01");
            if (agent != null)
            {
                agent.WorkflowDefinitionId = dispatcherForAgent.Id;
                agent.UpdatedAt = DateTime.UtcNow;
                await _context.SaveChangesAsync();

                _logger.LogInformation(
                    "Linked helpdesk-01 to customer dispatcher: {Name}", dispatcherForAgent.Name);
            }
        }
    }

    private async Task<Agent> EnsureTestAgentExistsAsync()
    {
        var agent = await _context.Agents.FirstOrDefaultAsync(a => a.Name == "helpdesk-01");
        if (agent != null) return agent;

        // Get service accounts for LLM and ServiceNow (if they exist)
        var llmAccount = await _context.ServiceAccounts
            .FirstOrDefaultAsync(s => s.Provider.StartsWith("llm-"));
        var snowAccount = await _context.ServiceAccounts
            .FirstOrDefaultAsync(s => s.Provider == "servicenow");

        agent = new Agent
        {
            Name = "helpdesk-01",
            DisplayName = "Helpdesk Dispatch Agent",
            Description = "Primary helpdesk dispatch agent",
            IsEnabled = true,
            LlmServiceAccountId = llmAccount?.Id,
            ServiceNowAccountId = snowAccount?.Id,
            AssignmentGroup = "Helpdesk",
            Status = AgentStatus.Stopped
        };

        _context.Agents.Add(agent);
        await _context.SaveChangesAsync();

        _logger.LogInformation("Created test agent: {AgentName}", agent.Name);
        return agent;
    }
}
