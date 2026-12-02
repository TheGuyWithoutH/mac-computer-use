import type { ComputerUseToolResult } from "./contract.js";

export interface FocusPolicyParams {
  background_only?: boolean;
}

export function backgroundOnlyByDefault(): boolean {
  const policy = process.env.MAC_USE_FOCUS_POLICY;
  if (!policy) return false;
  if (policy === "background-only") return true;
  throw new Error("MAC_USE_FOCUS_POLICY must be background-only or unset.");
}

export type ListAppsParams = FocusPolicyParams;

export interface GetAppStateParams extends FocusPolicyParams {
  app: string;
}

export interface ClickParams extends FocusPolicyParams {
  app: string;
  click_count?: number;
  element_index?: string;
  mouse_button?: "left" | "right" | "middle";
  x?: number;
  y?: number;
}

export interface DragParams extends FocusPolicyParams {
  app: string;
  from_x: number;
  from_y: number;
  to_x: number;
  to_y: number;
}

export interface TypeTextParams extends FocusPolicyParams {
  app: string;
  text: string;
}

export interface PressKeyParams extends FocusPolicyParams {
  app: string;
  key: string;
}

export interface SetValueParams extends FocusPolicyParams {
  app: string;
  element_index: string;
  value: string;
}

export interface ScrollParams extends FocusPolicyParams {
  app: string;
  direction: string;
  element_index: string;
  pages?: number;
}

export interface PerformSecondaryActionParams extends FocusPolicyParams {
  action: string;
  app: string;
  element_index: string;
}

export interface ComputerUseBackend {
  listApps(params: ListAppsParams): Promise<ComputerUseToolResult>;
  getAppState(params: GetAppStateParams): Promise<ComputerUseToolResult>;
  click(params: ClickParams): Promise<ComputerUseToolResult>;
  drag(params: DragParams): Promise<ComputerUseToolResult>;
  typeText(params: TypeTextParams): Promise<ComputerUseToolResult>;
  pressKey(params: PressKeyParams): Promise<ComputerUseToolResult>;
  setValue(params: SetValueParams): Promise<ComputerUseToolResult>;
  scroll(params: ScrollParams): Promise<ComputerUseToolResult>;
  performSecondaryAction(params: PerformSecondaryActionParams): Promise<ComputerUseToolResult>;
}
