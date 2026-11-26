resource "azurerm_consumption_budget_resource_group" "main" {
  name              = "${var.prefix}-monthly-budget"
  resource_group_id = azurerm_resource_group.main.id
  amount            = var.budget_amount
  time_grain        = "Monthly"

  time_period {
    start_date = var.budget_start_date
  }

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      enabled        = true
      threshold      = notification.value
      operator       = "GreaterThanOrEqualTo"
      threshold_type = "Actual"
      contact_emails = [var.owner_email]
    }
  }

  lifecycle {
    # Azure normalises the start date; don't churn the budget every month.
    ignore_changes = [time_period]
  }
}
