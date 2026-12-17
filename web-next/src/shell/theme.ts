import { createContext } from "react"

export type ThemePreference = "light" | "dark" | "system"

export interface ThemeChoice {
  mode: "light" | "dark"
  setPreference: (preference: ThemePreference) => void
}

/** The app's single theme-choice hook, shared with the sidebar toggle. */
export const ThemeChoiceContext = createContext<ThemeChoice | null>(null)
