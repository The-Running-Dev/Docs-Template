export type Link = { label: string; href: string };

export type Badge = { alt: string; src: string };

/**
 * An achievement is either an HTML string, or a { heading: detail } record
 * (mirrors cvAchievementSchema in src/config/schemas.ts).
 *
 * HTML policy: CV text fields (about.body, quote, role summary, achievements)
 * are rendered as HTML, unsanitized. They are treated as trusted,
 * author-controlled content from the site owner's own CV data, including data
 * fetched from the owner's remote source. Do not feed third-party or
 * user-submitted text into these fields without sanitizing it first.
 */
export type Bullet = string | Record<string, string>;

export type Role = {
  icon?: string;
  company: string;
  title: string;
  location?: string;
  period: string;
  website?: string;
  summary?: string;
  achievements?: Bullet[];
  tech?: string;
};

export type Education = {
  school: string;
  degree: string;
  details?: string;
};

export type Project = {
  title: string;
  link?: string;
  description: string;
  tech: string;
  year: number | string;
};

export type OpenSourceContribution = {
  title: string;
  link?: string;
  description: string;
  impact: string;
  tech: string;
};

export type TimelineProject = {
  period: string;
  focus: string;
  projects: string[];
};

export type CVData = {
  header: {
    title: string;
    email?: string;
    phone?: string;
    links?: Link[];
  };
  about: {
    title: string;
    body: string;
  };
  badges?: Badge[];
  chips?: string[];
  timelineTitle: string;
  roles: Role[];
  educationTitle?: string;
  education?: Education[];
  projectsTitle?: string;
  projects?: Project[];
  openSourceTitle?: string;
  openSource?: OpenSourceContribution[];
  timelineProjectsTitle?: string;
  timelineProjects?: TimelineProject[];
  quote?: string;
};
