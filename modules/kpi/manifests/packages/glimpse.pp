# The glimpse desktop shell (its user units are configured by kpi::linux::glimpse).
class kpi::packages::glimpse {
  kpi::install { 'glimpse-desktop-bin': }
}
