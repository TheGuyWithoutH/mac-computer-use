import type { ComputerUseToolResult } from "./contract.js";

export type HelperMethod =
  | "check_permissions"
  | "list_apps"
  | "list_windows"
  | "get_app_state"
  | "click"
  | "drag"
  | "press_key"
  | "perform_secondary_action"
  | "set_value"
  | "type_text"
  | "scroll";

export interface HelperRequest {
  id: string;
  method: HelperMethod;
  params: Record<string, unknown>;
}

export interface HelperResponse {
  id: string;
  ok: boolean;
  result?: ComputerUseToolResult;
  error?: string;
}
