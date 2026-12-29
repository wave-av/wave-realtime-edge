import { describe, expect, it } from "vitest";
import { moqPublishContainerEnvVars } from "../../src/encoders/moq-publish-container.js";

describe("moqPublishContainerEnvVars", () => {
  it("hands over the key and turns join tokens on", () => {
    const env = { WAVE_MOQ_TOKEN: "test-key", WAVE_INTERNAL_SECRET: "other" };
    expect(moqPublishContainerEnvVars(env)).toEqual({ WAVE_MOQ_JOIN: "1", WAVE_MOQ_TOKEN: "test-key" });
  });

  it("hands over nothing without the key", () => {
    for (const env of [undefined, {}, { WAVE_MOQ_TOKEN: "" }]) expect(moqPublishContainerEnvVars(env)).toBeUndefined();
  });
});
