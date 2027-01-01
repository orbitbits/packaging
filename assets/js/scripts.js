document.querySelectorAll("[data-sortable-table]").forEach((table) => {
  const tbody = table.querySelector("tbody");
  const buttons = table.querySelectorAll("[data-sort-key]");

  const setIcon = (button, name) => {
    const icon = button.querySelector(".bi");
    if (icon) icon.className = `bi ${name}`;
  };

  buttons.forEach((button) => {
    button.addEventListener("click", () => {
      const key = button.dataset.sortKey;
      const current = table.dataset.sortKey === key ? table.dataset.sortDirection : "desc";
      const direction = current === "asc" ? "desc" : "asc";
      const multiplier = direction === "asc" ? 1 : -1;
      const rows = Array.from(tbody.querySelectorAll("tr"));
      const parentRows = rows.filter((row) => row.dataset.name === "../");
      const sortableRows = rows.filter((row) => row.dataset.name !== "../");

      sortableRows.sort((left, right) => {
        if (key === "size" || key === "date") {
          return (Number(left.dataset[key]) - Number(right.dataset[key])) * multiplier;
        }

        return left.dataset[key].localeCompare(right.dataset[key], undefined, {
          numeric: true,
          sensitivity: "base"
        }) * multiplier;
      });

      table.dataset.sortKey = key;
      table.dataset.sortDirection = direction;

      buttons.forEach((otherButton) => {
        otherButton.removeAttribute("aria-sort");
        setIcon(otherButton, "bi-chevron-expand");
      });
      button.setAttribute("aria-sort", direction === "asc" ? "ascending" : "descending");
      setIcon(button, direction === "asc" ? "bi-arrow-up" : "bi-arrow-down");

      tbody.replaceChildren(...parentRows, ...sortableRows);
    });
  });
});

document.querySelectorAll("[data-copy]").forEach((button) => {
  const label = button.querySelector("span");
  const icon = button.querySelector(".bi");
  let timer;

  button.addEventListener("click", async () => {
    const code = button.closest(".command-block")?.querySelector("code");
    if (!code || !navigator.clipboard) return;

    try {
      await navigator.clipboard.writeText(code.textContent.trim());
    } catch {
      return;
    }

    button.classList.add("is-copied");
    if (label) label.textContent = "Copied";
    if (icon) icon.className = "bi bi-check2";

    clearTimeout(timer);
    timer = setTimeout(() => {
      button.classList.remove("is-copied");
      if (label) label.textContent = "Copy";
      if (icon) icon.className = "bi bi-clipboard";
    }, 1800);
  });
});
