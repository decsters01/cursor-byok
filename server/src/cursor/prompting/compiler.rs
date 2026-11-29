//! Compiles stable Prompt specifications for Cursor modes.
use std::{collections::BTreeMap, path::PathBuf};

use crate::{
    cursor::services::knowledge,
    model::{ModelSpec, PromptSpec, ToolDefinition},
    Error, Result,
};

use super::{assets::runtime_expression, Mode, PromptAssets};

#[derive(Clone)]
pub struct PromptCompiler {
    assets: PromptAssets,
    global_rules_dir: Option<PathBuf>,
}

impl PromptCompiler {
    pub fn new(assets: PromptAssets) -> Self {
        Self {
            assets,
            global_rules_dir: None,
        }
    }

    /// Rules shared by every conversation, appended to the mode prompt.
    pub fn with_global_rules_dir(assets: PromptAssets, directory: impl Into<PathBuf>) -> Self {
        Self {
            assets,
            global_rules_dir: Some(directory.into()),
        }
    }

    pub fn runtime_message(&self, mode: Mode, values: &BTreeMap<&str, String>) -> Result<String> {
        render(&self.assets.mode(mode).runtime, values)
    }

    pub fn prompt_spec(
        &self,
        mode: Mode,
        model: &ModelSpec,
        dynamic_tools: &[ToolDefinition],
        suppress_subagent_progress: bool,
    ) -> Result<PromptSpec> {
        let mut tools = self.tools(mode, suppress_subagent_progress);
        let mut dynamic_tools = dynamic_tools.to_vec();
        dynamic_tools.sort_by(|left, right| left.name.cmp(&right.name));
        append_dynamic_tools(&mut tools, dynamic_tools)?;
        if !model.supports_image_generation {
            tools.retain(|tool| tool.name != "GenerateImage");
        }
        let fake_model_name = model
            .display_name
            .as_deref()
            .unwrap_or(model.model_id.as_str());
        let instructions = self
            .assets
            .mode(mode)
            .prompt
            .replace("{{FAKE_MODEL_NAME}}", fake_model_name);
        Ok(PromptSpec {
            instructions: self.append_global_rules(instructions)?,
            tools,
        })
    }

    fn append_global_rules(&self, instructions: String) -> Result<String> {
        let Some(directory) = &self.global_rules_dir else {
            return Ok(instructions);
        };
        let rules = knowledge::global_rules_section(directory)?;
        if rules.is_empty() {
            return Ok(instructions);
        }
        Ok(format!("{instructions}\n\n{rules}"))
    }

    fn tools(&self, mode: Mode, suppress_subagent_progress: bool) -> Vec<ToolDefinition> {
        let mut tools = self.assets.mode(mode).tools.clone();
        if mode == Mode::Subagent && suppress_subagent_progress {
            tools.retain(|tool| tool.name != "UpdateCurrentStep");
        }
        tools
    }
}

fn render(template: &str, values: &BTreeMap<&str, String>) -> Result<String> {
    let expression = runtime_expression();
    let mut output = String::with_capacity(template.len());
    let mut cursor = 0;
    for capture in expression.captures_iter(template) {
        let token = capture.get(0).expect("runtime template token");
        let name = &capture[1];
        let value = values
            .get(name)
            .ok_or_else(|| Error::Protocol(format!("runtime template value is missing: {name}")))?;
        output.push_str(&template[cursor..token.start()]);
        output.push_str(value);
        cursor = token.end();
    }
    output.push_str(&template[cursor..]);
    Ok(output.replace("\r\n", "\n").trim().to_string())
}

fn append_dynamic_tools(
    tools: &mut Vec<ToolDefinition>,
    additions: Vec<ToolDefinition>,
) -> Result<()> {
    for tool in additions {
        if tools.iter().any(|existing| existing.name == tool.name) {
            return Err(Error::Protocol(format!(
                "dynamic MCP tool conflicts with a mode tool: {}",
                tool.name
            )));
        }
        tools.push(tool);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn compiler(global_rules_dir: Option<PathBuf>) -> PromptCompiler {
        PromptCompiler {
            assets: PromptAssets::embedded().unwrap(),
            global_rules_dir,
        }
    }

    fn model() -> ModelSpec {
        ModelSpec::new("model-hash")
    }

    #[test]
    fn prompt_spec_without_rules_matches_the_mode_prompt() {
        let without = compiler(None)
            .prompt_spec(Mode::Agent, &model(), &[], false)
            .unwrap();
        let empty_dir = tempfile::tempdir().unwrap();
        let with_empty = compiler(Some(empty_dir.path().to_path_buf()))
            .prompt_spec(Mode::Agent, &model(), &[], false)
            .unwrap();
        assert_eq!(without.instructions, with_empty.instructions);
    }

    #[test]
    fn shared_rules_are_appended_to_the_instructions() {
        let directory = tempfile::tempdir().unwrap();
        std::fs::write(directory.path().join("local-1.md"), "always write tests").unwrap();
        let prompt = compiler(Some(directory.path().to_path_buf()))
            .prompt_spec(Mode::Agent, &model(), &[], false)
            .unwrap();
        assert!(prompt.instructions.ends_with("</shared_user_rules>"));
        assert!(prompt.instructions.contains("always write tests"));
    }
}
