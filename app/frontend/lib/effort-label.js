// An effort as people read it. "default" (or nothing) is the one the model's
// provider uses, named from the model's { default, options }.
export function effortLabel(config, value) {
  const effort = !value || value === 'default' ? config?.default : value;
  return config?.options?.find((option) => option.value === effort)?.label || effort;
}
